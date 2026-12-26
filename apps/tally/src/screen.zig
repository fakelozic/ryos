//! Tally's one window, drawn by zui from the design prototype
//! (ryos/apps/tally/design/prototypes.html, the PC): the history column on the left, grouped by
//! day, with Deg/Rad and Clear at its foot; the display at the top right (the last sums, the sum
//! being typed and its answer); and the keys under it, three columns of science keys and the
//! phone calculator's twenty. The looks, the press light, the = move and Clear with its undo are
//! the phone calculator's (zroid-tools/apps/calculator/src/screen.zig). Every size here is the
//! prototype's, in logical pixels.
//!
//! Every key is a circle, in every look (on the phone Dot's are tiles; on the PC the user wanted
//! circles). A key acts when it goes down; a press runs Tally's dither light out from the pointer
//! inside the circle and fades in 0.3 s: the one textured thing in a flat, calm window, the break
//! that gives it character. Nothing grows, shrinks or shakes. = moves the sum up into the last
//! sums as the answer rises into its place. Clear dissolves the history in dots, with six seconds
//! to undo it.
//!
//! The keyboard types too (`queue`): digits, + − * / ^ % ! ( ) . , = Enter ⌫ Esc Delete, and the
//! functions by name (sin, cos, tan, ln, log, sqrt, pi, e, mod, exp).
//!
//! A click on the answer copies it, as Ctrl+C does. The line under the answer, empty after =,
//! says "Click to copy" while the pointer is on it and "Copied" for a moment after: as a copy
//! button's tooltip does on the web (GitHub's "Copy" then "Copied!"), in Tally's own quiet line.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;
const glow = draw.glow;
const text = zui.text;
const motion = zui.motion;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const ms = motion.ms;

const engine = @import("engine.zig");
const history = @import("history.zig");
const theme = @import("theme.zig");
const fonts_mod = @import("fonts.zig");
const label_mod = @import("label.zig");
const Face = fonts_mod.Face;
const Label = label_mod.Label;

// ── curves (CSS's, as the prototype names them) ─────────────────────────────────────────────

/// CSS `cubic-bezier(x1, y1, x2, y2)` as a zui curve.
fn Bezier(comptime x1: f64, comptime y1: f64, comptime x2: f64, comptime y2: f64) type {
    return struct {
        fn coord(s: f64, a: f64, b: f64) f64 {
            const r = 1 - s;
            return 3 * r * r * s * a + 3 * r * s * s * b + s * s * s;
        }
        fn slopeOf(s: f64, a: f64, b: f64) f64 {
            const r = 1 - s;
            return 3 * r * r * a + 6 * r * s * (b - a) + 3 * s * s * (1 - b);
        }
        /// The curve's own parameter where its x is `t`.
        fn solve(t: f64) f64 {
            var s = t;
            for (0..8) |_| {
                const d = slopeOf(s, x1, x2);
                if (@abs(d) < 1e-6) break;
                s -= (coord(s, x1, x2) - t) / d;
            }
            if (s >= 0 and s <= 1 and @abs(coord(s, x1, x2) - t) < 1e-6) return s;
            // Newton wandered off: halve instead.
            var lo: f64 = 0;
            var hi: f64 = 1;
            s = t;
            for (0..40) |_| {
                if (coord(s, x1, x2) < t) lo = s else hi = s;
                s = (lo + hi) / 2;
            }
            return s;
        }
        fn value(t: f64) f64 {
            return coord(solve(t), y1, y2);
        }
        fn slope(t: f64) f64 {
            const s = solve(t);
            const dx = slopeOf(s, x1, x2);
            return if (@abs(dx) < 1e-9) 0 else slopeOf(s, y1, y2) / dx;
        }
        const curve: motion.Curve = .{ .custom = .{ .value = value, .slope = slope } };
    };
}

/// The mode switch's disc: quick, then a long settle.
const settle = Bezier(0.3, 0.7, 0.2, 1).curve;
/// The card, the = move and a new history row.
const glide = Bezier(0.2, 0.8, 0.2, 1).curve;
/// CSS `ease`.
const ease = Bezier(0.25, 0.1, 0.25, 1).curve;
/// CSS `ease-out`.
const ease_out = Bezier(0, 0, 0.58, 1).curve;

/// A number that moves to each new target over a fixed time, from wherever it is (a CSS
/// transition).
const Tween = struct {
    from: f32,
    to: f32,
    at: u64 = 0,
    part: motion.Part,

    fn init(v: f32, length_ms: u64, curve: motion.Curve) Tween {
        return .{ .from = v, .to = v, .part = .{ .length = ms(length_ms), .curve = curve } };
    }

    fn valueAt(tw: Tween, now: u64) f32 {
        const p = tw.part.sample(tw.at, now).value;
        return tw.from + (tw.to - tw.from) * p;
    }

    /// Heads for `target` from now (the event's time), waiting `delay_ms` first.
    fn set(tw: *Tween, ui: *Ui, target: f32, delay_ms: u64) void {
        tw.setAt(target, ui.eventTime(), ui.motion, delay_ms);
    }

    /// `set` at time `at`; without `moving` it is there at once.
    fn setAt(tw: *Tween, target: f32, at: u64, moving: bool, delay_ms: u64) void {
        if (target == tw.to) return;
        tw.from = if (moving) tw.valueAt(at) else target;
        tw.to = target;
        tw.at = at;
        tw.part.start = ms(delay_ms);
    }

    fn jump(tw: *Tween, v: f32) void {
        tw.from = v;
        tw.to = v;
    }

    /// Where it is in this frame, asking for frames while it moves.
    fn get(tw: *Tween, ui: *Ui) f32 {
        if (tw.from == tw.to) return tw.to;
        const p = ui.progress(tw.part, tw.at);
        if (p >= 1) tw.from = tw.to;
        return tw.from + (tw.to - tw.from) * p;
    }
};

// ── the keys ────────────────────────────────────────────────────────────────────────────────

pub const Kind = enum { num, func, op, eq, sci };

pub const KeyDef = struct {
    words: []const u8,
    kind: Kind,
    key: engine.Key,
    back: bool = false,
};

/// The phone's twenty keys, row by row, then the fifteen science keys, row by row (the
/// prototype's `MAIN` and `SCI`).
pub const keys = [_]KeyDef{
    .{ .words = "AC", .kind = .func, .key = .clear },
    .{ .words = "( )", .kind = .func, .key = .bracket },
    .{ .words = "%", .kind = .func, .key = .pct },
    .{ .words = "÷", .kind = .op, .key = .{ .op = .div } },
    .{ .words = "7", .kind = .num, .key = .{ .digit = '7' } },
    .{ .words = "8", .kind = .num, .key = .{ .digit = '8' } },
    .{ .words = "9", .kind = .num, .key = .{ .digit = '9' } },
    .{ .words = "×", .kind = .op, .key = .{ .op = .mul } },
    .{ .words = "4", .kind = .num, .key = .{ .digit = '4' } },
    .{ .words = "5", .kind = .num, .key = .{ .digit = '5' } },
    .{ .words = "6", .kind = .num, .key = .{ .digit = '6' } },
    .{ .words = "−", .kind = .op, .key = .{ .op = .sub } },
    .{ .words = "1", .kind = .num, .key = .{ .digit = '1' } },
    .{ .words = "2", .kind = .num, .key = .{ .digit = '2' } },
    .{ .words = "3", .kind = .num, .key = .{ .digit = '3' } },
    .{ .words = "+", .kind = .op, .key = .{ .op = .add } },
    .{ .words = "0", .kind = .num, .key = .{ .digit = '0' } },
    .{ .words = ".", .kind = .num, .key = .point },
    .{ .words = "", .kind = .func, .key = .back, .back = true },
    .{ .words = "=", .kind = .eq, .key = .equals },

    .{ .words = "sin", .kind = .sci, .key = .{ .func = .sin } },
    .{ .words = "cos", .kind = .sci, .key = .{ .func = .cos } },
    .{ .words = "tan", .kind = .sci, .key = .{ .func = .tan } },
    .{ .words = "ln", .kind = .sci, .key = .{ .func = .ln } },
    .{ .words = "log", .kind = .sci, .key = .{ .func = .log } },
    .{ .words = "√", .kind = .sci, .key = .{ .func = .sqrt } },
    .{ .words = "x²", .kind = .sci, .key = .square },
    .{ .words = "xʸ", .kind = .sci, .key = .{ .op = .pow } },
    .{ .words = "n!", .kind = .sci, .key = .fact },
    .{ .words = "π", .kind = .sci, .key = .pi },
    .{ .words = "e", .kind = .sci, .key = .e },
    .{ .words = "mod", .kind = .sci, .key = .{ .op = .mod } },
    .{ .words = "±", .kind = .sci, .key = .negate },
    .{ .words = "eˣ", .kind = .sci, .key = .exp },
    .{ .words = "1/x", .kind = .sci, .key = .inv },
};
pub const key_count = keys.len;
const main_count = 20;

/// How long a press's light lasts.
const press_ms = 300;
/// How long the undo is offered after Clear.
const toast_ms = 6000;

// ── what the screen needs from the desktop ──────────────────────────────────────────────────

/// What the view is told about the desktop. `main.zig` fills it; tests fill it themselves.
pub const Env = struct {
    /// The desktop's colours are dark (KDE's window background).
    dark: bool = true,
};

/// A key typed on the keyboard, or a character pasted.
pub const Typed = union(enum) {
    /// A character: a digit, an operator, a letter of a function's name.
    char: u21,
    /// Enter: =.
    enter,
    /// ⌫: the last character.
    back,
    /// Ctrl+⌫: the whole sum.
    erase,
    /// Escape: closes the card, else clears the sum, else closes the window.
    escape,
    /// A whole number pasted in the e form ("1e3", "2.5E-7"): one number, not 1 × e × 3.
    number: f64,
};

const Queued = struct { typed: Typed, at: u64 };

/// The most keys and characters waiting for the next frame: far more than the longest sum
/// (`engine.max_tokens`, with names such as "sqrt(" five characters each) and the 4 KiB a paste
/// is read up to, so no paste the sum could hold is cut.
pub const max_queued = 1 << 16;

// ── state ───────────────────────────────────────────────────────────────────────────────────

const Press = struct { key: u8, at: u64, x: f32, y: f32 };

/// The = move: what the old layout was, so the sum can shrink into the last sums from where it
/// was and the answer rise from the line under it.
const Tape = struct {
    at: u64,
    /// The sum's size on its own line before =.
    sum_size: f32,
    /// The answer line's size before =.
    res_size: f32,
};

const Wipe = struct {
    /// When it starts.
    at: u64,
    /// Backwards: the undo bringing the history back.
    back: bool,
};

/// The names the keyboard spells out, and what each puts in.
const words = [_]struct { []const u8, engine.Key }{
    .{ "sin", .{ .func = .sin } },
    .{ "cos", .{ .func = .cos } },
    .{ "tan", .{ .func = .tan } },
    .{ "ln", .{ .func = .ln } },
    .{ "log", .{ .func = .log } },
    .{ "sqrt", .{ .func = .sqrt } },
    .{ "pi", .pi },
    .{ "e", .e },
    .{ "exp", .exp },
    .{ "mod", .{ .op = .mod } },
};

pub const App = struct {
    gpa: std.mem.Allocator,
    saved: history.Saved = .{},
    hist: history.History,
    /// What Clear took, while it can be undone.
    undo: history.History,
    data_dir: []const u8 = "",
    /// The `history.hashOf` of the file as this window last wrote or read it: another window
    /// has replaced it when it differs (`shared.zig`).
    known: ?u64 = null,

    /// How much of each look shows: one of them all of it, or two or more while they change.
    look_w: [theme.looks]Tween = .{ .init(1, 250, ease), .init(0, 250, ease), .init(0, 250, ease) },
    /// Glow's light behind the keys, and the small one on its tile.
    light: glow.Painter,
    tile_light: glow.Painter,
    dark_t: Tween = .init(1, 250, ease),
    card_open: bool = false,
    card_t: Tween = .init(0, 220, glide),
    tile_on: [theme.looks]Tween = .{ .init(1, 250, ease_out), .init(0, 250, ease_out), .init(0, 250, ease_out) },
    sky_t: Tween = .init(1, 420, ease),
    morph_t: Tween = .init(1, 450, settle),
    rays_t: Tween = .init(0, 300, ease),
    stars_a: Tween = .init(1, 300, ease),
    stars_s: Tween = .init(1, 450, settle),
    live_t: Tween = .init(1, 220, ease_out),
    toast_t: Tween = .init(0, 220, ease_out),
    /// The mode switch's pill: 0 on Basic, 1 on Science.
    switch_t: Tween = .init(0, 220, glide),
    /// How far in the science keys are: 0 with Basic, 1 with Science, between while they come
    /// or go. The window widens or narrows with them (`width_asked`).
    sci_t: Tween = .init(0, 280, glide),
    hover_t: [key_count]Tween = @splat(.init(0, 280, ease_out)),
    /// The tracks start where the saved state says (`settle`), on the first frame.
    settled: bool = false,

    presses: [8]?Press = @splat(null),
    /// Where the keys' labels go, worked out once per face and size.
    labels: label_mod.Cache = .{},

    /// How far the history column is scrolled down from its newest sum.
    list_scroll: f32 = 0,
    /// The farthest it scrolls, as the last frame found it.
    list_max: f32 = 0,
    /// The newest sum arrived in the column: when, and how far it pushed the others down.
    arrive_at: ?u64 = null,
    arrive_dy: f32 = 0,

    tape: ?Tape = null,
    toast_at: ?u64 = null,
    toast_n: usize = 0,
    wipe: ?Wipe = null,

    /// Letters typed towards a function's name ("si" on the way to "sin").
    word: [8]u8 = undefined,
    word_len: u8 = 0,
    /// A function's name was just typed, and its bracket came with it ("sin("): a "(" typed
    /// next is that one, not another.
    func_open: bool = false,
    /// Keys typed since the last frame, with their times (up to `max_queued`).
    queued: std.ArrayList(Queued) = .empty,

    /// The last frame's layout, for the wheel.
    geo: ?Geo = null,
    /// The colour behind everything, for the window to clear to.
    bg: Color = .black,
    /// A press on the window's empty parts: the window should move with the pointer.
    move_asked: bool = false,
    button_asked: ?zui.ui.window_buttons.Button = null,
    /// What the window's own buttons show: it is the one in use, and as big as the screen.
    window: struct { active: bool = true, maximized: bool = false } = .{},
    /// Escape on an empty sum: the window should close.
    close_asked: bool = false,
    /// A click on the answer: the window should put it on the clipboard (`copyText`), then set
    /// `copied`.
    copy_asked: bool = false,
    /// The clipboard took the number just now: "Copied" goes up under the answer.
    copied: bool = false,
    /// When "Copied" went up, while it stays.
    copied_at: ?u64 = null,
    copied_t: Tween = .init(0, 220, ease_out),
    /// Where the answer was drawn, while there is one (for tests).
    answer_rect: ?Rect = null,
    /// What the line under the answer said in the last frame (for tests).
    note: Note = .none,
    /// Where the card's tiles were drawn: the looks, then the mode (for tests).
    tiles: [theme.looks + 1]Rect = @splat(.{}),
    /// Where the undo's button was drawn, while it is offered (for tests).
    undo_btn: ?Rect = null,
    /// Where the mode switch was drawn: its track, then Basic's and Science's places (for tests).
    switch_rects: [3]Rect = @splat(.{}),
    /// While the science keys come or go: the window's width without them (view pixels). It
    /// widens from there by their width, or narrows back to it.
    widen_base: ?f32 = null,
    /// The width (view pixels) the window should take before this frame is built again.
    width_asked: ?f32 = null,
    /// The width and scale the last frame was built at, to see the window's width cross the
    /// science keys' (`fitKeys`).
    fit_last: ?Fit = null,

    const Fit = struct { w: u32, scale: draw.Scale };

    pub fn init(gpa: std.mem.Allocator) App {
        return .{ .gpa = gpa, .hist = .init(gpa), .undo = .init(gpa), .light = .{ .gpa = gpa }, .tile_light = .{ .gpa = gpa } };
    }

    pub fn deinit(app: *App) void {
        app.hist.deinit();
        app.undo.deinit();
        app.queued.deinit(app.gpa);
        app.light.deinit();
        app.tile_light.deinit();
    }

    /// Reads what was kept in `dir` (and keeps things there from now on).
    pub fn load(app: *App, dir: []const u8) void {
        app.data_dir = dir;
        app.known = history.loadSeen(app.gpa, dir, &app.saved, &app.hist);
        app.settled = false;
    }

    /// Shows the basic keys or the science keys too (KCalc's modes). From the next frame they
    /// come or go, and the window widens or narrows with them (`width_asked`).
    pub fn setKeys(app: *App, k: history.Keys) void {
        if (app.saved.settings.keys == k) return;
        app.saved.settings.keys = k;
        app.save();
    }

    /// Keeps everything now.
    pub fn save(app: *App) void {
        if (history.saveSeen(app.gpa, app.data_dir, &app.saved, &app.hist)) |h| app.known = h;
    }

    fn dark(app: *const App, env: Env) bool {
        return switch (app.saved.settings.mode) {
            .system => env.dark,
            .dark => true,
            .light => false,
        };
    }

    /// Takes a key typed at `at`; the next frame acts on it.
    pub fn queue(app: *App, t: Typed, at: u64) void {
        if (app.queued.items.len == max_queued) return;
        app.queued.append(app.gpa, .{ .typed = t, .at = at }) catch {};
    }

    /// Takes pasted text: whatever a sum can be made of goes in, the rest is left out. A number
    /// in the e form ("1e3", "-2.5E-7", as a copied answer can be) goes in whole; an e on its
    /// own is Euler's.
    pub fn paste(app: *App, words_in: []const u8, at: u64) void {
        if (!std.unicode.utf8ValidateSlice(words_in)) return;
        var i: usize = 0;
        while (i < words_in.len) {
            if (eNumber(words_in, i)) |end| {
                // Too big for a number ("1e999"): it can't go in, and 1 × e × 999 isn't it.
                const v = std.fmt.parseFloat(f64, words_in[i..end]) catch std.math.inf(f64);
                if (std.math.isFinite(v)) app.queue(.{ .number = v }, at);
                i = end;
                continue;
            }
            const n = std.unicode.utf8ByteSequenceLength(words_in[i]) catch unreachable;
            app.queue(.{ .char = std.unicode.utf8Decode(words_in[i..][0..n]) catch unreachable }, at);
            i += n;
        }
    }

    /// The number on screen for the clipboard: the answer, or what the sum comes to so far.
    pub fn copyText(app: *const App, buf: *[engine.max_text]u8) ?[]const u8 {
        const v = app.saved.calc.value() orelse return null;
        return engine.plain(v, buf);
    }

    /// The wheel turned by `dy` logical pixels with the pointer at (`x`, `y`): the history column
    /// scrolls if it is there, as far as the last frame found it goes. True if anything moved.
    pub fn wheel(app: *App, x: f32, y: f32, dy: f32) bool {
        const g = app.geo orelse return false;
        if (!g.list.contains(x, y)) return false;
        const before = app.list_scroll;
        app.list_scroll = std.math.clamp(app.list_scroll + dy, 0, app.list_max);
        return app.list_scroll != before;
    }
};

/// Where a number in the e form that starts at `i` ends: digits, maybe a point and digits (or
/// a point and digits alone), then e or E, maybe a sign, and digits ("1e3", "2.5E-7", ".5e3").
/// Null if there isn't one, or if `i` is inside a number ("12e3" is read from its 1).
fn eNumber(s: []const u8, i: usize) ?usize {
    const digit = std.ascii.isDigit;
    if (i > 0 and (digit(s[i - 1]) or s[i - 1] == '.' or s[i - 1] == ',')) return null;
    var k = i;
    while (k < s.len and digit(s[k])) k += 1;
    if (k + 1 < s.len and s[k] == '.' and digit(s[k + 1])) {
        k += 1;
        while (k < s.len and digit(s[k])) k += 1;
    }
    if (k == i or k == s.len or (s[k] != 'e' and s[k] != 'E')) return null;
    k += 1;
    if (k < s.len and (s[k] == '+' or s[k] == '-')) k += 1;
    const exp = k;
    while (k < s.len and digit(s[k])) k += 1;
    if (k == exp) return null;
    return k;
}

// ── layout ──────────────────────────────────────────────────────────────────────────────────

/// The window's size as designed for each mode: the history column, the display, and the keys
/// at their own size with the room around them. The science keys add three columns and the
/// space before them.
pub fn sizeFor(k: history.Keys) [2]u32 {
    const grid = Geo.keysSize(k);
    return .{ @intFromFloat(Geo.tape_w + 2 * Geo.side + grid[0]), @intFromFloat(Geo.disp_h + grid[1] + Geo.under) };
}

/// The smallest size these keys fit in: as wide as designed, so the keys keep their size, and as
/// tall as the keys under the display at its least.
pub fn minFor(k: history.Keys) [2]u32 {
    const grid = Geo.keysSize(k);
    return .{ sizeFor(k)[0], @intFromFloat(Geo.disp_least + grid[1] + Geo.under) };
}

/// The window's smallest size, with either keys: Basic's, so a Science window can be made
/// narrower than its keys need, and they go (`fitKeys`).
pub fn least() [2]u32 {
    return minFor(.basic);
}

/// Made narrower than this (view pixels), the window closes the science keys: they no longer fit.
pub const science_fits = minFor(.science)[0];
/// Made this wide, it opens them: a little past where they fit, so an edge held near the line
/// doesn't open and close them with every pixel.
pub const science_opens = science_fits + 8;

pub const Geo = struct {
    win: Rect,
    /// Which keys show.
    keys: history.Keys,
    /// The history column, its heading's line, its list and its foot.
    tape: Rect,
    head_y: f32,
    /// The top row's middle, on a whole pixel: the HISTORY heading (by its capitals), the look
    /// button and the mode switch all sit on it.
    head_mid: f32,
    list: Rect,
    foot: Rect,
    look_btn: Rect,
    /// Everything right of the history column.
    main: Rect,
    /// The display's inside: the last sums, the sum and the answer line.
    disp: Rect,
    /// The keys' grid.
    grid: Rect,
    col_w: f32,
    row_h: f32,
    /// A key's circle.
    d: f32,
    /// How far in the science keys are (`App.sci_t`): with less than 1 they are on their way, and
    /// can't be clicked.
    sci: f32,
    /// The science keys are going. They can't be clicked, and if the window is already too
    /// narrow for them (made so by hand) they slide out under the history column rather than
    /// squeeze the rest.
    going: bool,

    const col_gap = 4;
    const row_gap = 5;
    /// The space between the science keys and the rest.
    const split = 12;
    /// A key's cell. The keys keep this size in a bigger window, and the display takes the room
    /// (more of the last sums show); only a window too small for them shrinks them.
    const cell_w = 55;
    const cell_h = 49;
    /// How much wider than tall a cell may be, when a short window shrinks the keys.
    const widest = 1.25;
    const tape_w = 200;
    /// The room left and right of the keys, and under them.
    const side = 16;
    const under = 14;
    /// From the window's top to the keys: as designed (three last sums show over the sum), and at
    /// the least (the sum and the line under it).
    const disp_h = 158;
    const disp_least = 120;

    /// The keys' grid at their own size.
    fn keysSize(k: history.Keys) [2]f32 {
        const cols: f32 = if (k == .science) 7 else 4;
        return .{ cols * cell_w + gapsOf(k), 5 * cell_h + 4 * row_gap };
    }

    /// The width of the spaces between a row's keys.
    fn gapsOf(k: history.Keys) f32 {
        return if (k == .science) split + 7 * col_gap else 3 * col_gap;
    }

    /// The spaces between a row's keys with the science keys `sci` of the way in.
    fn fixedOf(sci: f32) f32 {
        return gapsOf(.basic) + sci * (gapsOf(.science) - gapsOf(.basic));
    }

    /// How much wider the science keys make the grid (and the window).
    pub const science_extra = keysSize(.science)[0] - keysSize(.basic)[0];

    pub fn of(win_size: [2]u32, head_line: f32, keys_shown: history.Keys) Geo {
        return at(win_size, head_line, if (keys_shown == .science) 1 else 0, false);
    }

    /// The layout with the science keys `sci` of the way in, coming or `going`. They come in at
    /// the left of the rest, which keep their place at the right; a window that widens by
    /// `science_extra` times `sci` keeps every key its size. A window too small shrinks the keys
    /// to fit, except that keys going don't count: they slide out at the left instead.
    pub fn at(win_size: [2]u32, head_line: f32, sci: f32, going: bool) Geo {
        const win: Rect = .{ .w = @floatFromInt(win_size[0]), .h = @floatFromInt(win_size[1]) };
        const tape: Rect = .{ .w = @min(tape_w, win.w), .h = win.h };
        // On the middle of the title bar, with the window's own buttons.
        const head_y: f32 = (zui.ui.WindowButtons.bar - head_line) / 2;
        const foot_h: f32 = 8 + 26;
        const foot: Rect = .{ .x = tape.x + 12, .y = win.h - 12 - foot_h, .w = tape.w - 24, .h = foot_h };
        const list_y = head_y + head_line + 6;
        const head_mid: f32 = zui.ui.WindowButtons.bar / 2;
        const main: Rect = .{ .x = tape.right(), .w = @max(win.w - tape.right(), 0), .h = win.h };
        // The keys at their own size, smaller only where the window can't fit them (with the
        // display at its least). They sit at the bottom right, under the sum's end, and the
        // display takes everything over them.
        const room_w = @max(main.w - 2 * side, 0);
        const room_h = @max(win.h - under - disp_least, 0);
        const row_h = @min(cell_h, @max(room_h - 4 * row_gap, 0) / 5);
        const fit = if (going) 0 else sci;
        const col_w = @min(cell_w, row_h * widest, @max(room_w - fixedOf(fit), 0) / (4 + 3 * fit));
        const grid_w = (4 + 3 * sci) * col_w + fixedOf(sci);
        const grid_h = 5 * row_h + 4 * row_gap;
        // At the right of the room (past its left edge if keys going don't fit).
        const grid: Rect = .{ .x = main.x + side + room_w - grid_w, .y = win.h - under - grid_h, .w = grid_w, .h = grid_h };
        const u = @max(28, @floor(@min(col_w, row_h)));
        return .{
            .win = win,
            .keys = if (sci > 0) .science else .basic,
            .tape = tape,
            .head_y = head_y,
            .head_mid = head_mid,
            .list = .{ .x = tape.x + 12, .y = list_y, .w = tape.w - 24, .h = @max(foot.y - list_y, 0) },
            .foot = foot,
            .look_btn = .{ .x = tape.right() - 12 - 30, .y = head_mid - 15, .w = 30, .h = 30 },
            .main = main,
            .disp = .{ .x = main.x + 26, .y = 10, .w = @max(main.w - 52, 0), .h = @max(grid.y - 18, 0) },
            .grid = grid,
            .col_w = col_w,
            .row_h = row_h,
            .d = @floor(@min(u * 0.98, @min(col_w, row_h))),
            .sci = sci,
            .going = going and sci > 0,
        };
    }

    /// Whether key `i` is shown.
    pub fn shows(g: Geo, i: usize) bool {
        return i < main_count or g.keys == .science;
    }

    /// Key `i`'s cell: where a click counts (empty when it isn't shown).
    pub fn cell(g: Geo, i: usize) Rect {
        if (!g.shows(i)) return .{};
        const sci = i >= main_count;
        const k = if (sci) i - main_count else i;
        const per: usize = if (sci) 3 else 4;
        const row: f32 = @floatFromInt(k / per);
        const col: f32 = @floatFromInt(k % per);
        const y = g.grid.y + row * (g.row_h + row_gap);
        // The basic keys at the grid's right; the science keys left of them, past the gap (on
        // their way in, partly left of the grid).
        const basic_x = g.grid.right() - (4 * g.col_w + 3 * col_gap);
        const x0 = if (sci) basic_x - split - 4 * col_gap - 3 * g.col_w else basic_x;
        return .{ .x = x0 + col * (g.col_w + col_gap), .y = y, .w = g.col_w, .h = g.row_h };
    }

    /// Key `i`'s circle.
    pub fn face(g: Geo, i: usize) Rect {
        const c = g.cell(i);
        return .{ .x = c.x + (c.w - g.d) / 2, .y = c.y + (c.h - g.d) / 2, .w = g.d, .h = g.d };
    }
};

// ── text helpers ────────────────────────────────────────────────────────────────────────────

fn style(face: Face, sz: f32) text.Style {
    return .{ .face = face.id(), .size = sz };
}

fn lineOf(ui: *Ui, s: text.Style) f32 {
    return ui.fonts.get(s.face).lineHeight(s.size);
}

/// The biggest size up to `base` at which `w` fits `room` (the prototype's `fit`).
fn fitSize(ui: *Ui, face: Face, w: []const u8, base: f32, min: f32, room: f32) f32 {
    const need = text.measure(ui.fonts, style(face, base), w);
    if (room > 0 and need > room) return @max(min, @floor(base * room / need));
    return base;
}

/// One line drawn with its right edge at `right` and its line box (`line` tall, CSS-style: the
/// glyphs' own box centred in it) ending at `bottom`.
fn rightLine(ui: *Ui, s: text.Style, w: []const u8, right: f32, bottom: f32, line: f32, color: Color) void {
    if (w.len == 0 or color.a <= 0) return;
    const width = text.measure(ui.fonts, s, w);
    const top = bottom - line + (line - lineOf(ui, s)) / 2;
    _ = text.render.addMeasured(&ui.list, ui.fonts, s, right - width, top, color, w, width, null) catch |e| ui.fail(e);
}

/// One line from (`x`, `y`), cut with "…" past `room`.
fn leftLine(ui: *Ui, s: text.Style, w: []const u8, x: f32, y: f32, room: ?f32, color: Color) void {
    if (w.len == 0 or color.a <= 0) return;
    _ = text.addText(&ui.list, ui.fonts, s, x, y, color, w, room) catch |e| ui.fail(e);
}

/// `w` from `x`, centred down on `mid` as a key's label is (`label.place`): HISTORY by its
/// capitals, so it lines up with the look button and the mode switch.
fn headLine(ui: *Ui, app: *App, w: []const u8, x: f32, mid: f32, color: Color) void {
    const s = headStyle();
    const p = app.labels.get(ui.fonts, s, w);
    const top = mid + p.baseline - ui.fonts.get(s.face).ascent(s.size);
    _ = text.render.addMeasured(&ui.list, ui.fonts, s, x, top, color, w, p.width, null) catch |e| ui.fail(e);
}

fn element(ui: *Ui, name: []const u8) void {
    ui.list.element(zui.ui.id.of(ui.scopeId(), name)) catch |e| ui.fail(e);
}

fn elementN(ui: *Ui, name: []const u8, n: u64) void {
    ui.list.element(zui.ui.id.ofValue(zui.ui.id.of(ui.scopeId(), name), n)) catch |e| ui.fail(e);
}

fn handleN(ui: *Ui, name: []const u8, n: usize, rect: Rect) zui.ui.drag.Handle {
    var buf: [24]u8 = undefined;
    return ui.handle(std.fmt.bufPrint(&buf, "{s}{d}", .{ name, n }) catch name, rect);
}

fn box(ui: *Ui, rect: Rect, s: draw.BoxStyle, shadow: ?draw.Shadow) void {
    ui.list.box(rect, s, shadow) catch |e| ui.fail(e);
}

fn circle(ui: *Ui, cx: f32, cy: f32, r: f32, color: Color) void {
    box(ui, .{ .x = cx - r, .y = cy - r, .w = 2 * r, .h = 2 * r }, .{ .radius = r, .exponent = draw.circle_exponent, .fill = color }, null);
}

fn faded(c: Color, a: f32) Color {
    return c.withAlpha(c.a * a);
}

/// A click that let go where it began: on `r`.
fn clicked(ui: *Ui, h: zui.ui.drag.Handle, r: Rect) bool {
    var hit = false;
    while (ui.dragged(h)) |d| switch (d.phase) {
        .release => hit = hit or r.contains(d.x, d.y),
        else => {},
    };
    return hit;
}

// ── the view ────────────────────────────────────────────────────────────────────────────────

/// Draws the window for `ui.time()` and acts on what the hand and the keyboard did.
pub fn view(ui: *Ui, app: *App, env: Env) void {
    const settings = &app.saved.settings;
    const dark = app.dark(env);
    if (!app.settled) {
        app.settled = true;
        settleTracks(app, dark);
    }
    for (&app.look_w, 0..) |*w, i| w.set(ui, if (@backingInt(settings.look) == i) 1 else 0, 0);
    app.dark_t.set(ui, if (dark) 1 else 0, 0);
    setMode(app, ui, dark);

    const dark_t = app.dark_t.get(ui);
    var looks: [theme.looks]theme.Palette = undefined;
    var weights: [theme.looks]f32 = undefined;
    for (&looks, &weights, &app.look_w, 0..) |*p, *w, *tw, i| {
        p.* = theme.at(@fromBackingInt(@intCast(i)), dark_t);
        w.* = tw.get(ui);
    }
    const pal = theme.blend(&looks, weights);
    app.bg = pal.bg;
    fitKeys(ui, app);
    const q = scienceIn(ui, app);
    const g = Geo.at(ui.info.size, lineOf(ui, headStyle()), q, app.sci_t.to == 0);
    app.geo = g;

    ui.column(.{});
    defer ui.end();
    _ = ui.place(g.win.w, g.win.h);

    // The keyboard first: what was typed shows in this frame.
    drain(ui, app, g);

    // Input and drawing in one pass, bottom-most first (a later handle is on top).
    element(ui, "bg");
    box(ui, g.win, .{ .fill = pal.bg }, null);
    const bg = ui.handle("bg", g.win);
    while (ui.dragged(bg)) |d| switch (d.phase) {
        .grab => app.move_asked = true,
        else => {},
    };

    lightBehind(ui, app, g, weights[@backingInt(theme.Look.glow)], dark_t);
    column(ui, app, g, &pal);
    const sw = switchRects(ui, g);
    display(ui, app, g, &pal, sw[0]);
    modeSwitch(ui, app, g, &pal, sw);
    if (ui.windowButtons(.{ .width = g.win.w }, .{ .ink = pal.muted, .lit = pal.ink, .plate = faded(pal.ink, 0.08), .active = app.window.active, .maximized = app.window.maximized })) |which| app.button_asked = which;
    keypad(ui, app, g, &pal);
    toast(ui, app, g, &pal);
    card(ui, app, env, g, &pal, &looks);
}

/// The science keys open by themselves when the window is made wide enough for them, and close
/// when it is made too narrow: by the person dragging an edge, maximising, tiling, or back. Only
/// a width that crosses the line counts, so Basic picked in a wide window stays. The window
/// following a click (or another window's pick) is not being resized by anyone, and a zoom
/// changes the view's width with its scale: neither counts.
fn fitKeys(ui: *Ui, app: *App) void {
    const now: App.Fit = .{ .w = ui.info.size[0], .scale = ui.info.scale };
    const last = app.fit_last orelse now;
    app.fit_last = now;
    if (app.widen_base != null or last.scale.per120 != now.scale.per120) return;
    const k: history.Keys = if (last.w < science_opens and now.w >= science_opens)
        .science
    else if (last.w >= science_fits and now.w < science_fits)
        .basic
    else
        return;
    if (app.saved.settings.keys == k) return;
    app.setKeys(k);
    // Straight to the keys' track, so `scienceIn` doesn't take it for a click and resize the
    // window: the window has the width it was given.
    app.sci_t.set(ui, if (k == .science) 1 else 0, 0);
}

/// How far in the science keys are this frame. While they come or go, the window is asked to
/// widen or narrow with them, by their width, from the width it had without them.
fn scienceIn(ui: *Ui, app: *App) f32 {
    const target: f32 = if (app.saved.settings.keys == .science) 1 else 0;
    if (app.sci_t.to != target) {
        if (app.widen_base == null) {
            const w: f32 = @floatFromInt(ui.info.size[0]);
            app.widen_base = w - app.sci_t.to * Geo.science_extra;
        }
        app.sci_t.set(ui, target, 0);
    }
    const q = app.sci_t.get(ui);
    if (app.widen_base) |base| {
        const want = base + q * Geo.science_extra;
        if (@abs(want - @as(f32, @floatFromInt(ui.info.size[0]))) >= 0.5) app.width_asked = want;
        if (q == target) app.widen_base = null;
    }
    return q;
}

/// Glow's light, from the window's bottom right corner up behind the keys, `a` of it.
fn lightBehind(ui: *Ui, app: *App, g: Geo, a: f32, dark: f32) void {
    if (a <= 0) return app.light.forget();
    const f = ui.info.scale.factor();
    const to = g.main.snapped(ui.info.scale);
    const need: u32 = @intFromFloat(@ceil(to.w * f));
    if (need == 0) return;
    const high: u32 = @intFromFloat(@ceil(glow.Picture.tall * f));
    // A bit wider than needed: a window growing by a few pixels a frame isn't painted anew each time.
    var pic: glow.Picture = .{ .width = std.mem.alignForward(u32, need, 256), .height = high, .scale = f, .dark = dark >= 0.5 };
    if (app.light.now) |x| if (x.width >= need and x.width <= pic.width + 512) {
        pic.width = x.width;
    };
    app.light.want(pic) catch return;
    // Between dark and light it goes out and comes back in the other's inks.
    const shown = a * @abs(2 * dark - 1);
    if (shown <= 0) return;
    element(ui, "light");
    ui.list.pushClip(to) catch |e| ui.fail(e);
    const w = @as(f32, @floatFromInt(pic.width)) / f;
    const h = @as(f32, @floatFromInt(pic.height)) / f;
    ui.list.image(.{ .rect = .{ .x = to.right() - w, .y = to.bottom() - h, .w = w, .h = h }, .image = .{ .pixels = app.light.pixels, .width = pic.width, .height = pic.height, .id = app.light.id }, .opacity = shown }) catch |e| ui.fail(e);
    ui.list.popClip() catch |e| ui.fail(e);
}

/// The one warm or red colour of a look, for Undo, its six seconds and the wipe's edge.
fn accentOf(look: theme.Look, pal: *const theme.Palette) Color {
    return switch (look) {
        .quiet => pal.op_ink,
        .dot => pal.eq,
        .glow => pal.accent,
    };
}

fn settleTracks(app: *App, dark: bool) void {
    const s = app.saved.settings;
    const d: f32 = if (dark) 1 else 0;
    app.dark_t.jump(d);
    for (&app.look_w, &app.tile_on, 0..) |*w, *on, i| {
        const v: f32 = if (@backingInt(s.look) == i) 1 else 0;
        w.jump(v);
        on.jump(v);
    }
    app.sky_t.jump(d);
    app.morph_t.jump(d);
    app.rays_t.jump(1 - d);
    app.stars_a.jump(d);
    app.stars_s.jump(d);
    app.live_t.jump(if (app.saved.calc.done) 0 else 1);
    app.switch_t.jump(if (s.keys == .science) 1 else 0);
    app.sci_t.jump(if (s.keys == .science) 1 else 0);
}

fn setMode(app: *App, ui: *Ui, dark: bool) void {
    const v: f32 = if (dark) 1 else 0;
    app.sky_t.set(ui, v, 0);
    app.morph_t.set(ui, v, 0);
    // The rays come back a moment after the disc starts to shrink; the stars come out once the
    // moon is most of the way there.
    app.rays_t.set(ui, 1 - v, if (dark) 0 else 80);
    app.stars_a.set(ui, v, if (dark) 150 else 0);
    app.stars_s.set(ui, v, if (dark) 150 else 0);
}

// ── typing ──────────────────────────────────────────────────────────────────────────────────

fn drain(ui: *Ui, app: *App, g: Geo) void {
    for (app.queued.items) |q| typeOne(ui, app, g, q.typed, q.at);
    app.queued.clearRetainingCapacity();
}

fn typeOne(ui: *Ui, app: *App, g: Geo, t: Typed, at: u64) void {
    if (t != .char) app.func_open = false;
    switch (t) {
        .char => |c| typeChar(ui, app, g, c, at),
        .number => |v| {
            commitWord(ui, app, g, at);
            act(ui, app, g, .{ .use = v }, at);
        },
        .enter => {
            commitWord(ui, app, g, at);
            act(ui, app, g, .equals, at);
        },
        .back => {
            if (app.word_len > 0) {
                app.word_len -= 1;
                return;
            }
            act(ui, app, g, .back, at);
        },
        .erase => {
            app.word_len = 0;
            act(ui, app, g, .clear, at);
        },
        .escape => {
            if (app.card_open) return openCard(app, ui, false);
            if (app.word_len > 0) {
                app.word_len = 0;
                return;
            }
            if (app.saved.calc.len == 0) {
                app.close_asked = true;
                return;
            }
            act(ui, app, g, .clear, at);
        },
    }
}

fn typeChar(ui: *Ui, app: *App, g: Geo, c: u21, at: u64) void {
    const after_func = app.func_open;
    app.func_open = false;
    // A letter goes towards a function's name.
    if (c < 128 and std.ascii.isAlphabetic(@intCast(c))) {
        const l = std.ascii.toLower(@intCast(c));
        // "x" for times, but not in the middle of "exp".
        if (l == 'x' and !prefixOfAny(app.word[0..app.word_len], 'x')) {
            commitWord(ui, app, g, at);
            return act(ui, app, g, .{ .op = .mul }, at);
        }
        if (!prefixOfAny(app.word[0..app.word_len], l)) {
            // Not on the way to a name any more: what was there goes if it is one, and the
            // letter starts again.
            commitWord(ui, app, g, at);
            if (!prefixOfAny("", l)) return;
        }
        app.word[app.word_len] = l;
        app.word_len += 1;
        // A whole name that nothing longer starts with is put in at once.
        const w = app.word[0..app.word_len];
        if (named(w)) |key| if (!longerName(w)) {
            app.word_len = 0;
            act(ui, app, g, key, at);
        };
        return;
    }
    // "sqrt(81)": the bracket after the name is already there.
    if (after_func and (c == '(' or c == '[' or c == '{')) return;
    commitWord(ui, app, g, at);
    const key: engine.Key = switch (c) {
        '0'...'9' => .{ .digit = @intCast(c) },
        '.', ',' => .point,
        '+' => .{ .op = .add },
        '-', 0x2212, 0x2013, 0x2014 => .{ .op = .sub },
        '*', 0xd7, 0xb7, 0x2219, 0x22c5 => .{ .op = .mul },
        '/', 0xf7, 0x2215, ':' => .{ .op = .div },
        '^' => .{ .op = .pow },
        '%' => .pct,
        '!' => .fact,
        '(', '[', '{' => .open,
        ')', ']', '}' => .close,
        '=', '\n', '\r' => .equals,
        0x3c0 => .pi,
        0x221a => .{ .func = .sqrt },
        0xb2 => .square,
        else => return,
    };
    act(ui, app, g, key, at);
}

/// Whether some name starts with `w` and then `l`.
fn prefixOfAny(w: []const u8, l: u8) bool {
    for (words) |n| {
        const name = n[0];
        if (name.len > w.len and std.mem.startsWith(u8, name, w) and name[w.len] == l) return true;
    }
    return false;
}

fn named(w: []const u8) ?engine.Key {
    for (words) |n| if (std.mem.eql(u8, n[0], w)) return n[1];
    return null;
}

fn longerName(w: []const u8) bool {
    for (words) |n| if (n[0].len > w.len and std.mem.startsWith(u8, n[0], w)) return true;
    return false;
}

/// The letters typed so far, put in if they are a name, dropped if not.
fn commitWord(ui: *Ui, app: *App, g: Geo, at: u64) void {
    if (app.word_len == 0) return;
    const w = app.word[0..app.word_len];
    app.word_len = 0;
    if (named(w)) |key| act(ui, app, g, key, at);
}

/// A key from the keyboard: what it does, and the light on its key as if it were clicked.
fn act(ui: *Ui, app: *App, g: Geo, key: engine.Key, at: u64) void {
    // A typed bracket lights the bracket key.
    const lit: engine.Key = switch (key) {
        .open, .close => .bracket,
        else => key,
    };
    for (keys, 0..) |k, i| {
        if (!std.meta.eql(k.key, lit) or !g.shows(i)) continue;
        const f = g.face(i);
        addPress(app, .{ .key = @intCast(i), .at = at, .x = f.x + f.w / 2, .y = f.y + f.h / 2 });
        break;
    }
    pressKey(ui, app, g, key, at);
    app.func_open = key == .func;
}

// ── keypad ──────────────────────────────────────────────────────────────────────────────────

/// What key `i` looks like.
const KeyLook = struct {
    label: Label,
    ink: Color,
    face_color: Color,
    /// The press's light.
    light: Color,
};

/// Key `i`'s label in `look`, on a circle `d` wide.
pub fn labelOf(i: usize, look: theme.Look, d: f32) Label {
    const k = keys[i];
    const dot = look == .dot;
    const face: Face = if (look == .quiet) .light else if (dot and k.kind == .num) .mono else .display;
    // + − × ÷ = have less ink than a digit at the same size: a little bigger, they look as big.
    const share: f32 = switch (k.kind) {
        .num => 0.42,
        .op, .eq => 0.48,
        .func, .sci => 0.34,
    };
    var s = style(face, share * d);
    s.tabular = k.kind == .num;
    return if (k.back) .{ .back = 0.46 * d } else .{ .text = .{ .words = k.words, .style = s } };
}

fn keyLook(i: usize, look: theme.Look, d: f32, pal: *const theme.Palette) KeyLook {
    const k = keys[i];
    const dot = look == .dot;
    const label = labelOf(i, look, d);
    // Face, label.
    const c: [2]Color = switch (k.kind) {
        .num => .{ pal.key, pal.key_ink },
        .func => .{ pal.fn_face, pal.fn_ink },
        .op => .{ pal.op, pal.op_ink },
        .eq => .{ pal.eq, pal.eq_ink },
        .sci => .{ pal.sci, pal.sci_ink },
    };
    // The light is the accent where it shows; on a key filled with a colour, that key's own ink.
    const light = if (k.kind == .eq) pal.eq_ink else if (!dot) pal.op_ink else if (k.kind == .op) pal.op_ink else pal.ink;
    return .{ .label = label, .ink = c[1], .face_color = c[0], .light = light };
}

fn keypad(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette) void {
    const now = ui.time();
    const look = app.saved.settings.look;
    for (0..key_count) |i| {
        const cell = g.cell(i);
        if (cell.w < 1 or cell.h < 1) continue;
        // The science keys on their way in or out: coming out from beside the history column,
        // fading, and not for clicking yet.
        const moving = i >= main_count and (g.sci < 1 or g.going);
        if (moving and cell.right() <= g.main.x) continue;
        // Where the circle shows (its edges on whole pixels): the label goes in its middle.
        const f = g.face(i).snapped(ui.info.scale);
        var held = false;
        if (!moving) {
            const h = handleN(ui, "key", i, cell);
            while (ui.dragged(h)) |d| switch (d.phase) {
                .grab => {
                    addPress(app, .{ .key = @intCast(i), .at = ui.eventTime(), .x = d.x, .y = d.y });
                    clickKey(ui, app, g, keys[i].key, ui.eventTime());
                },
                else => {},
            };
            held = h.held;
            app.hover_t[i].set(ui, if (h.hovered or h.held) 1 else 0, 0);
        } else app.hover_t[i].jump(0);
        const hover = app.hover_t[i].get(ui);

        var kl = keyLook(i, look, g.d, pal);
        if (moving) {
            kl.face_color = faded(kl.face_color, g.sci);
            kl.ink = faded(kl.ink, g.sci);
            ui.list.pushClip(g.main) catch |e| ui.fail(e);
        }
        defer if (moving) ui.list.popClip() catch |e| ui.fail(e);
        elementN(ui, "key", i);
        const round: draw.BoxStyle = .{ .radius = g.d / 2, .exponent = draw.circle_exponent };
        if (kl.face_color.a > 0) {
            var s = round;
            s.fill = kl.face_color;
            box(ui, f, s, null);
        }
        if (hover > 0) {
            var s = round;
            s.fill = faded(kl.ink, 0.06 * hover);
            box(ui, f, s, null);
        }
        // With reduced motion a held key only darkens, as the prototype's :active does.
        if (!ui.motion and held) {
            var s = round;
            s.fill = faded(kl.ink, 0.16);
            box(ui, f, s, null);
        }
        if (ui.motion and !moving) pressLight(ui, app, i, kl, f, now);
        label_mod.add(&ui.list, ui.fonts, &app.labels, kl.label, f, kl.ink) catch |e| ui.fail(e);
    }
}

/// A key clicked, with letters typed towards a name waiting: AC drops them, ⌫ takes one back,
/// and any other key puts in the name they make (and drops them if they make none) before it
/// acts, as a typed key does.
fn clickKey(ui: *Ui, app: *App, g: Geo, key: engine.Key, at: u64) void {
    app.func_open = false;
    switch (key) {
        .clear => app.word_len = 0,
        .back => if (app.word_len > 0) {
            app.word_len -= 1;
            return;
        },
        else => commitWord(ui, app, g, at),
    }
    pressKey(ui, app, g, key, at);
}

fn addPress(app: *App, p: Press) void {
    // A key's new press replaces its old one; otherwise a free slot, or the oldest.
    var slot: usize = 0;
    var oldest: u64 = std.math.maxInt(u64);
    for (app.presses, 0..) |q, i| {
        if (q) |old| {
            if (old.key == p.key) {
                slot = i;
                break;
            }
            if (old.at < oldest) {
                oldest = old.at;
                slot = i;
            }
        } else if (oldest != 0) {
            oldest = 0;
            slot = i;
        }
    }
    app.presses[slot] = p;
}

fn pressLight(ui: *Ui, app: *App, i: usize, kl: KeyLook, f: Rect, now: u64) void {
    for (&app.presses) |*slot| {
        const p = slot.* orelse continue;
        if (p.key != i) continue;
        const t = @as(f32, @floatFromInt(now -| p.at)) / @as(f32, @floatFromInt(ms(press_ms)));
        if (t >= 1) {
            slot.* = null;
            continue;
        }
        ui.request(.frame);
        ui.list.dithered(f, .{
            .burst = .{
                .radius = f.w / 2,
                .exponent = draw.circle_exponent,
                .light = .{
                    .from = .{ p.x, p.y },
                    .t = t,
                    .color = kl.light,
                    // As fine as the light behind the keys.
                    .dot = if (app.saved.settings.look == .glow) 1 else 2,
                },
            },
        }) catch |e| ui.fail(e);
    }
}

fn pressKey(ui: *Ui, app: *App, g: Geo, key: engine.Key, at: u64) void {
    const calc = &app.saved.calc;
    calc.angle = app.saved.calc.angle;
    if (key != .equals) {
        var answered: ?f64 = null;
        _ = calc.press(key, &answered);
        app.live_t.setAt(if (calc.done) 0 else 1, at, ui.motion, 0);
        return;
    }
    if (calc.len == 0 or calc.done) return;
    // What the screen shows now, for the move.
    var sum_buf: [engine.max_shown]u8 = undefined;
    const sum = engine.show(calc.sum(), &sum_buf);
    var res_buf: [engine.max_signed + 2]u8 = undefined;
    const res = previewText(calc, &res_buf);
    const face = dispFace(app.saved.settings.look);
    const sum_size = fitSize(ui, face, sum, big_sum, 16, g.disp.w);
    const res_size = fitSize(ui, face, res, res_base, 13, g.disp.w);

    var answered: ?f64 = null;
    if (calc.press(.equals, &answered) != .answered) return;
    const v = answered.?;
    app.hist.add(sum, v, history.nowMs()) catch {};
    const items = app.hist.items();
    const new_day = items.len < 2 or history.Day.of(items[items.len - 2].ms).n != history.Day.of(items[items.len - 1].ms).n;
    app.tape = .{ .at = at, .sum_size = sum_size, .res_size = res_size };
    app.live_t.jump(0);
    app.arrive_at = at;
    app.arrive_dy = itemHeight(ui, app.saved.settings.look) + if (new_day) dayHeight(ui) else 0;
    app.list_scroll = 0;
    app.save();
}

fn previewText(calc: *const engine.Calc, buf: *[engine.max_signed + 2]u8) []const u8 {
    const v = calc.preview() orelse return "";
    var f: [engine.max_signed]u8 = undefined;
    const s = engine.signed(v, &f);
    // "=10", without a space, as the sum above it.
    return std.fmt.bufPrint(buf, "={s}", .{s}) catch "";
}

// ── display ─────────────────────────────────────────────────────────────────────────────────

/// What the line under the answer says: nothing, how to copy it (the pointer is on it), or that
/// it was copied.
pub const Note = enum {
    none,
    hint,
    copied,

    pub fn text(n: Note) []const u8 {
        return switch (n) {
            .none => "",
            .hint => "Click to copy",
            .copied => "Copied",
        };
    }
};

/// How long "Copied" stays before it fades.
const copied_ms = 1500;

/// The big number: the sum being typed, then the answer after =.
const big_sum = 40;
const big_answer = 46;
/// The line under the sum: its answer so far, or what went wrong.
const res_base = 22;
/// "Click to copy" and "Copied" in that line: a caption, as small as a last sum's row.
const note_size = 13;
/// A last sum's row in the display: the sum, then its answer after it.
const drow_sum = 14;
const drow_answer = 16;
const drow_gap = 10;

fn dispFace(look: theme.Look) Face {
    return if (look == .dot) .mono else .display;
}

fn rowFace(look: theme.Look) Face {
    return if (look == .dot) .mono else .text;
}

fn drowHeight(ui: *Ui, look: theme.Look) f32 {
    const f = rowFace(look);
    return 2 + @max(lineOf(ui, style(f, drow_sum)), lineOf(ui, style(f, drow_answer)));
}

fn display(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette, avoid: Rect) void {
    const look = app.saved.settings.look;
    const calc = &app.saved.calc;
    const face = dispFace(look);
    const room = g.disp.w;

    // The sum (or the answer), the letters typed towards a name, and the line under it.
    var expr_buf: [engine.max_shown]u8 = undefined;
    const answer = calc.done and calc.len == 1 and calc.tokens[0] == .num;
    const expr = if (answer)
        engine.signed(calc.tokens[0].num, expr_buf[0..engine.max_signed])
    else
        engine.show(calc.sum(), &expr_buf);
    const word = app.word[0..app.word_len];
    const empty = calc.len == 0 and word.len == 0;
    const expr_words = if (empty) "0" else expr;
    var whole_buf: [engine.max_shown + 8]u8 = undefined;
    const whole = std.fmt.bufPrint(&whole_buf, "{s}{s}", .{ expr_words, word }) catch expr_words;
    const expr_size = fitSize(ui, face, whole, if (calc.done) big_answer else big_sum, 16, room);
    var res_buf: [engine.max_signed + 2]u8 = undefined;
    const res: []const u8 = if (calc.failed) |f| f.text() else if (!calc.done) previewText(calc, &res_buf) else "";
    const res_size = fitSize(ui, face, res, res_base, 13, room);
    const res_line = 1.2 * res_size;
    const expr_line = 1.22 * expr_size;
    const right = g.disp.right();
    const res_bottom = g.disp.bottom();
    const expr_bottom = res_bottom - res_line;

    // The answer, after =: a click copies it. With the pointer on it, the empty line under it
    // says so, then "Copied" once the clipboard has it.
    var on_answer = false;
    app.answer_rect = null;
    if (answer) {
        const w = text.measure(ui.fonts, style(face, expr_size), expr_words);
        const r: Rect = .{ .x = right - w, .y = expr_bottom - expr_line, .w = w, .h = expr_line };
        const h = ui.handle("answer", r);
        if (clicked(ui, h, r)) app.copy_asked = true;
        on_answer = h.hovered;
        app.answer_rect = r;
    }
    const copied_a = copiedNow(ui, app, answer);
    app.note = if (!answer) .none else if (app.copied_at != null or copied_a > 0) .copied else if (on_answer) .hint else .none;
    const rows_y: f32 = zui.ui.WindowButtons.bar;
    const rows_area: Rect = .{ .x = g.disp.x, .y = rows_y, .w = g.disp.w, .h = @max(expr_bottom - expr_line - rows_y, 0) };

    // The = move.
    var tape_p: f32 = 1;
    if (app.tape) |t| {
        tape_p = ui.progress(.{ .length = ms(340), .curve = glide }, t.at);
        if (tape_p >= 1) app.tape = null;
    }

    // Nothing here reaches into the history column: a sum too long for the line even at its
    // smallest is cut at the display's left edge, with its end (where typing happens) in sight.
    element(ui, "disp");
    const clip: Rect = .{ .x = g.disp.x, .y = 0, .w = @max(g.main.right() - g.disp.x, 0), .h = g.grid.y };
    ui.list.pushClip(clip) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);

    lastSums(ui, app, g, rows_area, pal, tape_p, avoid);

    element(ui, "expr");
    const es = style(face, expr_size);
    if (app.tape) |t| {
        // The answer rises from the line under the sum and grows into place.
        const from_line = 1.2 * t.res_size;
        const scale = std.math.lerp(from_line / expr_line, 1, tape_p);
        const bottom = std.math.lerp(res_bottom, expr_bottom, tape_p);
        rightLine(ui, style(face, expr_size * scale), expr_words, right, bottom, expr_line * scale, pal.ink);
    } else {
        const word_w = if (word.len > 0) text.measure(ui.fonts, es, word) else 0;
        rightLine(ui, es, expr_words, right - word_w, expr_bottom, expr_line, if (empty) pal.muted else pal.ink);
        // The letters on the way to a name, waiting.
        rightLine(ui, es, word, right, expr_bottom, expr_line, pal.muted);
        // Cut at the left, it fades out there, as the last sums do at the top.
        if (room > 0 and text.measure(ui.fonts, es, whole) > room) {
            element(ui, "cut");
            var grad: draw.Gradient = .{ .rect = .{ .x = g.disp.x, .y = expr_bottom - expr_line, .w = @min(24, room), .h = expr_line }, .angle = 90, .stop_count = 2 };
            grad.stops[0] = .{ .at = 0, .color = pal.bg };
            grad.stops[1] = .{ .at = 1, .color = pal.bg.withAlpha(0) };
            ui.list.gradient(grad) catch |err| ui.fail(err);
        }
    }
    element(ui, "res");
    rightLine(ui, style(face, res_size), res, right, res_bottom, res_line, if (calc.failed != null) pal.err else pal.muted);
    if (app.note != .none) {
        // In the answer's line under it, which is empty after =: the answer doesn't move.
        element(ui, "note");
        const words_ = app.note.text();
        const a: f32 = if (app.note == .copied) copied_a else 1;
        rightLine(ui, style(face, fitSize(ui, face, words_, note_size, 11, room)), words_, right, res_bottom, res_line, faded(pal.muted, a));
    }
}

/// How much "Copied" shows (0 to 1), after the window copied the answer (`copied`). It goes
/// when the answer does.
fn copiedNow(ui: *Ui, app: *App, answer: bool) f32 {
    const now = ui.time();
    if (app.copied) {
        app.copied = false;
        if (answer) {
            app.copied_at = now;
            app.copied_t.setAt(1, now, ui.motion, 0);
        }
    }
    if (!answer) {
        app.copied_at = null;
        app.copied_t.jump(0);
        return 0;
    }
    if (app.copied_at) |at| {
        if (now >= at + ms(copied_ms)) {
            app.copied_at = null;
            app.copied_t.setAt(0, at + ms(copied_ms), ui.motion, 0);
        } else ui.request(.{ .at = at + ms(copied_ms) });
    }
    return app.copied_t.get(ui);
}

/// The last sums over the sum being typed, newest lowest, each "sum  answer"; a click puts its
/// answer in. Older ones fade out at the top.
/// A row that would run into `avoid` (the mode switch) is left out: it is the oldest shown, under
/// the fade.
fn lastSums(ui: *Ui, app: *App, g: Geo, area: Rect, pal: *const theme.Palette, tape_p: f32, avoid: Rect) void {
    const look = app.saved.settings.look;
    const f = rowFace(look);
    if (area.h <= 0) return;
    // While Clear's wipe runs, what it is wiping fades out here (and back in for the undo).
    var source = &app.hist;
    var shown: f32 = 1;
    if (wipeNow(app, ui)) |w| {
        if (!app.wipe.?.back) source = &app.undo;
        shown = 1 - w;
    }
    const items = source.items();
    const row_h = drowHeight(ui, look);
    const ss = style(f, drow_sum);
    const as = style(f, drow_answer);
    const live_a = app.live_t.get(ui);
    // While = moves, the older rows rise from one row lower.
    const rise = if (app.tape != null) row_h * (1 - tape_p) else 0;

    ui.list.pushClip(area) catch |e| ui.fail(e);
    var y = area.bottom();
    var i = items.len;
    var amount_buf: [engine.max_signed]u8 = undefined;
    while (i > 0 and y > area.y - row_h) {
        i -= 1;
        const e = items[i];
        const newest = i == items.len - 1;
        const bottom = y + if (newest) 0 else rise;
        const r: Rect = .{ .x = area.x, .y = bottom - row_h, .w = area.w, .h = row_h };
        y -= row_h;
        if (r.bottom() <= area.y) continue;
        const amount = engine.signed(e.value, &amount_buf);
        const aw = text.measure(ui.fonts, as, amount);
        const left = area.right() - aw - drow_gap - text.measure(ui.fonts, ss, e.sum);
        if (r.y < avoid.bottom() + 2 and left < avoid.right() + 12) continue;
        const h = handleN(ui, "drow", i, r);
        if (clicked(ui, h, r) and shown == 1) pressKey(ui, app, g, .{ .use = e.value }, ui.eventTime());
        elementN(ui, "drow", @bitCast(e.ms +% @as(i64, @intCast(i))));
        const a: f32 = if (newest) live_a else 1;
        const ink = if (h.hovered) pal.ink else faded(pal.ink, 0.88);
        rightLine(ui, as, amount, area.right(), r.bottom(), row_h, faded(ink, a * shown));
        // The newest sum is drawn flying while = moves it (below).
        if (!(newest and app.tape != null))
            rightLine(ui, ss, e.sum, area.right() - aw - drow_gap, r.bottom(), row_h, faded(pal.muted, shown));
    }
    // Older sums fade out at the top.
    element(ui, "fade");
    var grad: draw.Gradient = .{ .rect = .{ .x = area.x, .y = area.y, .w = area.w, .h = @min(24, area.h) }, .angle = 180, .stop_count = 2 };
    grad.stops[0] = .{ .at = 0, .color = pal.bg };
    grad.stops[1] = .{ .at = 1, .color = pal.bg.withAlpha(0) };
    ui.list.gradient(grad) catch |err| ui.fail(err);
    ui.list.popClip() catch |e| ui.fail(e);

    // The newest sum, shrinking into its row from where it was.
    if (app.tape) |t| if (items.len > 0) {
        const e = items[items.len - 1];
        const amount = engine.signed(e.value, &amount_buf);
        const to_right = area.right() - text.measure(ui.fonts, as, amount) - drow_gap;
        const from_line = 1.22 * t.sum_size;
        // It was the line above the old answer line, which ended at the display's bottom.
        const from_bottom = g.disp.bottom() - 1.2 * t.res_size;
        const scale = std.math.lerp(from_line / row_h, 1, tape_p);
        const bottom = std.math.lerp(from_bottom, area.bottom(), tape_p);
        const r = std.math.lerp(g.disp.right(), to_right, tape_p);
        element(ui, "flying");
        rightLine(ui, style(f, drow_sum * scale), e.sum, r, bottom, row_h * scale, pal.muted);
    };
}

// ── the mode switch ─────────────────────────────────────────────────────────────────────────

const switch_words = [2][]const u8{ "Basic", "Science" };

/// The switch's track and its two options, at the top left of the keys' side.
pub fn switchRects(ui: *Ui, g: Geo) [3]Rect {
    const s = style(.text, 12);
    const h: f32 = 24;
    const x0 = g.main.x + 16;
    const y = g.head_mid - h / 2;
    var out: [3]Rect = undefined;
    var x = x0 + 2;
    for (switch_words, 0..) |w, i| {
        const ow = text.measure(ui.fonts, s, w) + 20;
        out[1 + i] = .{ .x = x, .y = y + 2, .w = ow, .h = h - 4 };
        x += ow;
    }
    out[0] = .{ .x = x0, .y = y, .w = x + 2 - x0, .h = h };
    return out;
}

/// Basic or Science, as KCalc's modes: a track with a pill that slides to the one chosen.
fn modeSwitch(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette, r: [3]Rect) void {
    app.switch_rects = r;
    if (r[0].right() > g.win.w) return;
    const chosen = app.saved.settings.keys;
    var hover: [2]bool = undefined;
    for (0..2) |i| {
        const h = handleN(ui, "keys", i, r[1 + i]);
        hover[i] = h.hovered or h.held;
        if (clicked(ui, h, r[1 + i])) app.setKeys(if (i == 0) .basic else .science);
    }
    app.switch_t.set(ui, if (app.saved.settings.keys == .science) 1 else 0, 0);
    const t = app.switch_t.get(ui);
    element(ui, "switch");
    box(ui, r[0], .{ .radius = r[0].h / 2, .exponent = draw.circle_exponent, .fill = Color.hexAlpha(0x7f7f7f, 0.12) }, null);
    const pill: Rect = .{
        .x = std.math.lerp(r[1].x, r[2].x, t),
        .y = r[1].y,
        .w = std.math.lerp(r[1].w, r[2].w, t),
        .h = r[1].h,
    };
    box(ui, pill, .{ .radius = pill.h / 2, .exponent = draw.circle_exponent, .fill = faded(pal.ink, 0.1) }, null);
    const s = style(.text, 12);
    const line = lineOf(ui, s);
    for (switch_words, 0..) |w, i| {
        const on = (i == 1) == (chosen == .science);
        const ink = if (on or hover[i]) pal.ink else pal.muted;
        leftLine(ui, s, w, r[1 + i].x + 10, r[1 + i].y + (r[1 + i].h - line) / 2, null, ink);
    }
}

// ── the history column ──────────────────────────────────────────────────────────────────────

fn headStyle() text.Style {
    return .{ .face = Face.strong.id(), .size = 11, .spacing = 0.88 };
}

fn dayStyle() text.Style {
    return .{ .face = Face.text.id(), .size = 11, .spacing = 0.88 };
}

const item_sum = 13;
const item_answer = 16;

/// A history row's sum and answer: Dot's in its monospace font, as its display and keys.
fn itemStyles(look: theme.Look) [2]text.Style {
    if (look == .dot) return .{ style(.mono, item_sum), style(.mono, item_answer) };
    return .{ style(.text, item_sum), style(.medium, item_answer) };
}

fn itemHeight(ui: *Ui, look: theme.Look) f32 {
    const ss, const as = itemStyles(look);
    return 6 + lineOf(ui, ss) + lineOf(ui, as) + 6;
}

fn dayHeight(ui: *Ui) f32 {
    return 10 + lineOf(ui, dayStyle()) + 2;
}

fn column(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette) void {
    const now = ui.time();
    element(ui, "tape");
    box(ui, g.tape, .{ .fill = pal.tape }, null);
    box(ui, .{ .x = g.tape.right() - 1, .y = 0, .w = 1, .h = g.tape.h }, .{ .fill = pal.faint }, null);
    headLine(ui, app, "HISTORY", g.tape.x + 16, g.head_mid, pal.muted);
    lookButton(ui, app, g, pal);

    // While Clear's wipe runs, what it is wiping is still shown under it.
    const wipe_t = wipeNow(app, ui);
    const source: *history.History = if (wipe_t != null and !app.wipe.?.back) &app.undo else &app.hist;
    const items = source.items();
    const area = g.list;
    const item_h = itemHeight(ui, app.saved.settings.look);
    const day_h = dayHeight(ui);

    // How tall it all is, for the scroll's end.
    var total: f32 = 0;
    {
        var prev: ?i64 = null;
        var i = items.len;
        while (i > 0) {
            i -= 1;
            const d = history.Day.of(items[i].ms).n;
            if (prev == null or prev.? != d) total += day_h;
            prev = d;
            total += item_h;
        }
    }
    app.list_max = @max(total - area.h, 0);
    app.list_scroll = std.math.clamp(app.list_scroll, 0, app.list_max);

    // A new sum arrives at the top and pushes the rest down.
    var arrive: f32 = 1;
    if (app.arrive_at) |at| {
        arrive = ui.progress(.{ .length = ms(320), .curve = glide }, at);
        if (arrive >= 1) app.arrive_at = null;
    }
    const push = if (source == &app.hist) app.arrive_dy * (1 - arrive) else 0;

    ui.list.pushClip(area) catch |e| ui.fail(e);
    if (items.len == 0 and wipe_t == null) {
        const s = style(.text, 12);
        leftLine(ui, s, "Answers stay here,", area.x + 4, area.y + 10, area.w - 8, pal.muted);
        leftLine(ui, s, "even after you close it.", area.x + 4, area.y + 10 + lineOf(ui, s) + 2, area.w - 8, pal.muted);
    }
    var today_buf: [16]u8 = undefined;
    const today = history.Day.of(history.nowMs());
    var y = area.y - app.list_scroll;
    var i = items.len;
    var amount_buf: [engine.max_signed]u8 = undefined;
    while (i > 0 and y < area.bottom() + push) {
        i -= 1;
        const e = items[i];
        const newest = i == items.len - 1 and source == &app.hist;
        const shift: f32 = if (newest) 0 else push;
        const day = history.Day.of(e.ms);
        if (i == items.len - 1 or history.Day.of(items[i + 1].ms).n != day.n) {
            if (y + shift + day_h > area.y) {
                elementN(ui, "day", @bitCast(e.ms));
                const s = dayStyle();
                leftLine(ui, s, day.name(today, &today_buf), area.x + 4, y + shift + 10, null, pal.muted);
            }
            y += day_h;
        }
        const r: Rect = .{ .x = area.x, .y = y + shift, .w = area.w, .h = item_h };
        y += item_h;
        if (r.bottom() <= area.y or r.y >= area.bottom()) continue;
        const h = handleN(ui, "item", i, r);
        if (clicked(ui, h, r) and wipe_t == null) pressKey(ui, app, g, .{ .use = e.value }, ui.eventTime());
        elementN(ui, "item", @bitCast(e.ms +% @as(i64, @intCast(i))));
        // The newest slides in from just above, fading in.
        const a: f32 = if (newest) arrive else 1;
        const dy: f32 = if (newest) -6 * (1 - arrive) else 0;
        if (h.hovered or h.held) box(ui, r, .{ .radius = 9, .exponent = draw.circle_exponent, .fill = faded(pal.ink, if (h.held) 0.1 else 0.06) }, null);
        const ss, const as = itemStyles(app.saved.settings.look);
        leftLine(ui, ss, e.sum, r.x + 8, r.y + 6 + dy, r.w - 16, faded(pal.muted, a));
        leftLine(ui, as, engine.signed(e.value, &amount_buf), r.x + 8, r.y + 6 + lineOf(ui, ss) + dy, r.w - 16, faded(pal.ink, a));
    }
    if (wipe_t) |t| {
        element(ui, "wipe");
        ui.list.dithered(area, .{ .wipe = .{
            .t = t,
            .under = pal.tape,
            .edge = accentOf(app.saved.settings.look, pal),
            .dot = switch (app.saved.settings.look) {
                .quiet => 2,
                .dot => 4,
                .glow => 1,
            },
            .round = app.saved.settings.look == .dot,
        } }) catch |err| ui.fail(err);
    }
    ui.list.popClip() catch |e| ui.fail(e);
    _ = now;

    footBar(ui, app, g, pal);
}

fn footBar(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette) void {
    const s = style(.text, 12);
    const line = lineOf(ui, s);
    const by = g.foot.y + 8;
    const bh: f32 = 26;
    // Deg or Rad, as it is now; a click turns it to the other.
    const angle_words = if (app.saved.calc.angle == .deg) "Deg" else "Rad";
    const aw = text.measure(ui.fonts, s, angle_words) + 16;
    const ar: Rect = .{ .x = g.foot.x, .y = by, .w = aw, .h = bh };
    const science = g.keys == .science;
    const ha = ui.handle("angle", ar);
    if (clicked(ui, ha, ar) and science) {
        app.saved.calc.angle = if (app.saved.calc.angle == .deg) .rad else .deg;
        app.save();
    }
    const can_clear = app.hist.items().len > 0;
    const cw = text.measure(ui.fonts, s, "Clear") + 16;
    const cr: Rect = .{ .x = g.foot.right() - cw, .y = by, .w = cw, .h = bh };
    const hc = ui.handle("clear", cr);
    if (clicked(ui, hc, cr) and can_clear) clearHistory(app, ui);

    element(ui, "foot");
    for ([_]struct { Rect, zui.ui.drag.Handle, []const u8, bool }{
        .{ ar, ha, angle_words, true },
        .{ cr, hc, "Clear", can_clear },
    }, 0..) |b, n| {
        const r, const h, const w, const on = b;
        // Deg and Rad matter only to sin, cos and tan.
        if (n == 0 and !science) continue;
        if (on and (h.hovered or h.held)) box(ui, r, .{ .radius = 6, .exponent = draw.circle_exponent, .fill = faded(pal.ink, if (h.held) 0.1 else 0.06) }, null);
        const ink = if (!on) faded(pal.muted, 0.5) else if (h.hovered) pal.ink else pal.muted;
        leftLine(ui, s, w, r.x + 8, r.y + (r.h - line) / 2, null, if (n == 0) faded(ink, g.sci) else ink);
    }
}

// ── the look button and its card ────────────────────────────────────────────────────────────

fn lookButton(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette) void {
    const r = g.look_btn;
    const h = ui.handle("look", r);
    if (clicked(ui, h, r)) openCard(app, ui, !app.card_open);
    element(ui, "lookbtn");
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    if (h.hovered or h.held or app.card_open) circle(ui, cx, cy, r.w / 2, faded(pal.muted, if (h.held) 0.22 else 0.14));
    // It shows the look you are in: its ink and its =. Two 16 px discs, the second 6 px over the
    // first with a 2 px ring of the column's colour between (the prototype's swatch).
    const x0 = cx - 13;
    if (app.saved.settings.look == .dot) {
        box(ui, .{ .x = x0, .y = cy - 8, .w = 16, .h = 16 }, .{ .radius = 5, .exponent = 4, .fill = pal.key_ink }, null);
    } else circle(ui, x0 + 8, cy, 8, if (app.saved.settings.look == .glow) pal.op_ink else pal.key_ink);
    circle(ui, x0 + 18, cy, 10, pal.tape);
    circle(ui, x0 + 18, cy, 8, pal.eq);
}

fn openCard(app: *App, ui: *Ui, open: bool) void {
    app.card_open = open;
    app.card_t.set(ui, if (open) 1 else 0, 0);
}

fn card(ui: *Ui, app: *App, env: Env, g: Geo, pal: *const theme.Palette, looks: *const [theme.looks]theme.Palette) void {
    const t = app.card_t.get(ui);
    if (t <= 0 and !app.card_open) return app.tile_light.forget();
    const settings = &app.saved.settings;

    const head = style(.strong, 13);
    const head_line = lineOf(ui, head);
    const tile_h: f32 = 86;
    const tile_w: f32 = 110;
    // Two by two: the looks, and the mode after them.
    const w: f32 = 16 + tile_w + 10 + tile_w + 16;
    const h: f32 = 14 + head_line + 12 + tile_h + 10 + tile_h + 16;
    const x = @max(@min(g.look_btn.x - 8, g.win.w - w - 12), 12);
    const r: Rect = .{ .x = x, .y = g.look_btn.bottom() + 8 - 6 * (1 - t), .w = w, .h = h };
    const ty = r.y + 14 + head_line + 12;
    var tiles: [theme.looks + 1]Rect = undefined;
    for (&tiles, 0..) |*tr, i| tr.* = .{ .x = r.x + 16 + @as(f32, @floatFromInt(i % 2)) * (tile_w + 10), .y = ty + @as(f32, @floatFromInt(i / 2)) * (tile_h + 10), .w = tile_w, .h = tile_h };
    app.tiles = tiles;
    const dark = app.dark(env);

    // Input: a click anywhere else closes it, the look button too (this handle is over it);
    // the tiles are on top.
    if (app.card_open) {
        const out = ui.handle("outside", g.win);
        while (ui.dragged(out)) |d| switch (d.phase) {
            .grab => if (!r.contains(d.x, d.y)) openCard(app, ui, false),
            else => {},
        };
        const panel = ui.handle("card", r);
        while (ui.dragged(panel)) |_| {}
        for (tiles, 0..) |tr, i| {
            const ht = handleN(ui, "tile", i, tr);
            if (!clicked(ui, ht, tr)) continue;
            switch (i) {
                0...theme.looks - 1 => {
                    const look: theme.Look = @fromBackingInt(@intCast(i));
                    if (settings.look != look) {
                        settings.look = look;
                        app.save();
                    }
                },
                else => {
                    // Back to following the desktop when the choice is the desktop's.
                    const want_dark = !dark;
                    settings.mode = if (want_dark == env.dark) .system else if (want_dark) .dark else .light;
                    app.save();
                },
            }
        }
    }

    element(ui, "card");
    box(ui, r, .{
        .radius = 18,
        .exponent = draw.circle_exponent,
        .fill = faded(pal.sheet, t),
        .border = .{ .width = 1, .color = faded(pal.faint, t) },
    }, .{ .dy = 10, .blur = 30, .color = Color.black.withAlpha(0.3 * t) });
    if (t < 0.02) return;
    leftLine(ui, head, "Look", r.x + 18, r.y + 14, null, faded(pal.muted, t));
    for (looks, 0..) |*p, i| lookTile(ui, app, tiles[i], @fromBackingInt(@intCast(i)), p, i, t);
    modeTile(ui, app, tiles[theme.looks], t);
}

/// A look's tile is that look: its background, one row of its keys (1 2 3 =) and its name in its
/// own type, ringed in its own accent when chosen.
fn lookTile(ui: *Ui, app: *App, t: Rect, look: theme.Look, p: *const theme.Palette, i: usize, a: f32) void {
    app.tile_on[i].set(ui, if (app.saved.settings.look == look) 1 else 0, 0);
    const on = app.tile_on[i].get(ui);
    const dot = look == .dot;
    const radius: f32 = if (dot) 20 else 16;
    const exponent: f32 = if (dot) 4 else draw.circle_exponent;
    elementN(ui, "tile", i);
    if (on > 0) box(ui, t.inset(-4), .{ .radius = radius + 4, .exponent = exponent, .border = .{ .width = 2, .color = faded(p.eq, on * a) } }, null);
    box(ui, t, .{ .radius = radius, .exponent = exponent, .fill = faded(p.bg, a), .border = .{ .width = 1, .color = Color.hexAlpha(0x7f7f7f, 0.25 * a) } }, null);
    if (look == .glow) tileLight(ui, app, t.inset(1), radius - 1, a);

    const inside: Rect = .{ .x = t.x + 12, .y = t.y + 11, .w = t.w - 24, .h = t.h - 23 };
    // The name, after a dot that grows in when chosen.
    const name_style: text.Style = if (dot)
        .{ .face = Face.mono.id(), .size = 11.5, .spacing = 1.61 }
    else
        .{ .face = if (look == .glow) Face.medium.id() else Face.light.id(), .size = if (look == .glow) 13.5 else 14, .spacing = if (look == .glow) 0 else 0.14 };
    const name_line = lineOf(ui, style(.light, 14));
    const dot_w = 7 * on;
    if (dot_w > 0.1) box(ui, .{ .x = inside.x, .y = inside.y + name_line / 2 - 3.5, .w = dot_w, .h = 7 }, .{ .radius = 3.5, .exponent = draw.circle_exponent, .fill = faded(p.eq, a) }, null);
    const nl = lineOf(ui, name_style);
    leftLine(ui, name_style, switch (look) {
        .quiet => "Quiet",
        .dot => "DOT",
        .glow => "Glow",
    }, inside.x + dot_w + 7, inside.y + (name_line - nl) / 2, null, faded(p.ink, a));

    // 1 2 3 =, all round, as the keys are.
    const kd = @min((inside.w - 12) / 4, 24);
    const ky = inside.bottom() - kd;
    const ks: text.Style = switch (look) {
        .quiet => style(.light, 14),
        .dot => style(.mono, 12),
        .glow => style(.display, 13),
    };
    const tw = [_][]const u8{ "1", "2", "3", "=" };
    const step = (inside.w - kd) / 3;
    for (tw, 0..) |w, k| {
        const kr: Rect = .{ .x = inside.x + @as(f32, @floatFromInt(k)) * step, .y = ky, .w = kd, .h = kd };
        const eq = k == 3;
        const fill = if (eq) p.eq else p.key;
        if (fill.a > 0) box(ui, kr, .{ .radius = kd / 2, .exponent = draw.circle_exponent, .fill = faded(fill, a) }, null);
        label_mod.add(&ui.list, ui.fonts, &app.labels, .{ .text = .{ .words = w, .style = ks } }, kr, faded(if (eq) p.eq_ink else p.ink, a)) catch |e| ui.fail(e);
    }
}

/// The light on Glow's own tile, a small one of the one behind the keys.
fn tileLight(ui: *Ui, app: *App, t: Rect, radius: f32, a: f32) void {
    const dark = app.dark_t.get(ui);
    const at = t.snapped(ui.info.scale);
    const f = ui.info.scale.factor();
    const pic: glow.Picture = .{ .width = @intFromFloat(@round(at.w * f)), .height = @intFromFloat(@round(at.h * f)), .scale = f, .dark = dark >= 0.5, .size = 0.37 };
    if (pic.width == 0 or pic.height == 0) return;
    app.tile_light.want(pic) catch return;
    ui.list.image(.{ .rect = at, .radius = radius, .exponent = draw.circle_exponent, .image = .{ .pixels = app.tile_light.pixels, .width = pic.width, .height = pic.height, .id = app.tile_light.id }, .opacity = a * @abs(2 * dark - 1) }) catch |e| ui.fail(e);
}

/// The mode switch: a square, sky-coloured for the mode it is in, with the sun or the moon. Sun
/// and moon are one drawing: the disc grows and a second disc slides over it to leave a crescent,
/// while the rays shrink and turn away.
fn modeTile(ui: *Ui, app: *App, t: Rect, a: f32) void {
    const sky = app.sky_t.get(ui);
    const m = app.morph_t.get(ui);
    const rays_a = app.rays_t.get(ui);
    const stars_a = app.stars_a.get(ui);
    const stars_s = app.stars_s.get(ui);
    const top = faded(theme.mode_light.top.mix(theme.mode_dark.top, sky), a);
    const bottom = faded(theme.mode_light.bottom.mix(theme.mode_dark.bottom, sky), a);
    const ink = faded(theme.mode_light.ink.mix(theme.mode_dark.ink, sky), a);
    elementN(ui, "tile", 2);
    var grad: draw.Gradient = .{ .rect = t, .radius = 16, .exponent = draw.circle_exponent, .angle = 160, .stop_count = 2 };
    grad.stops[0] = .{ .at = 0, .color = top };
    grad.stops[1] = .{ .at = 1, .color = bottom };
    ui.list.gradient(grad) catch |e| ui.fail(e);

    // The drawing's 32-unit box, 34 px wide, in the middle.
    const k: f32 = 34.0 / 32.0;
    const ox = t.x + (t.w - 34) / 2;
    const oy = t.y + (t.h - 34) / 2;
    const disc_r = std.math.lerp(5.6, 9, m);
    circle(ui, ox + 16 * k, oy + 16 * k, disc_r * k, ink);
    // The cut: the sky drawn again over the disc, exactly the tile's gradient where it lies.
    const cx = ox + std.math.lerp(31, 21, m) * k;
    const cy = oy + std.math.lerp(1, 11.5, m) * k;
    const cr = 8 * k;
    if (std.math.hypot(cx - (ox + 16 * k), cy - (oy + 16 * k)) < cr + disc_r * k) {
        const r: Rect = .{ .x = cx - cr, .y = cy - cr, .w = 2 * cr, .h = 2 * cr };
        var cut: draw.Gradient = .{ .rect = r, .radius = cr, .exponent = draw.circle_exponent, .angle = 160, .stop_count = 2 };
        const ang = std.math.degreesToRadians(160.0);
        const dir = [2]f32{ @sin(ang), -@cos(ang) };
        const big = @abs(t.w * dir[0]) + @abs(t.h * dir[1]);
        const small = @abs(r.w * dir[0]) + @abs(r.h * dir[1]);
        const along = (cx - (t.x + t.w / 2)) * dir[0] + (cy - (t.y + t.h / 2)) * dir[1];
        const t0 = (along - small / 2) / big + 0.5;
        const t1 = (along + small / 2) / big + 0.5;
        cut.stops[0] = .{ .at = 0, .color = top.mix(bottom, std.math.clamp(t0, 0, 1)) };
        cut.stops[1] = .{ .at = 1, .color = top.mix(bottom, std.math.clamp(t1, 0, 1)) };
        ui.list.gradient(cut) catch |e| ui.fail(e);
    }
    // Eight rays, turning 60° and shrinking to 0.4 as they go.
    if (rays_a > 0.01) {
        var pts: [8][14][2]f32 = undefined;
        var contours: [8][]const [2]f32 = undefined;
        const turn = std.math.degreesToRadians(60 * m);
        const shrink = 1 - 0.6 * m;
        for (0..8) |ray| {
            const ra = std.math.degreesToRadians(@as(f32, @floatFromInt(ray)) * 45) + turn;
            capsule(&pts[ray], ra, 9.5 * shrink, 12 * shrink, 1.1 * shrink);
            contours[ray] = &pts[ray];
        }
        ui.list.path(.{ .x = ox, .y = oy, .w = 34, .h = 34 }, .{ 32, 32 }, &contours, .{ .fill = faded(ink, rays_a) }) catch |e| ui.fail(e);
    }
    // Two stars, coming out round their middle.
    if (stars_a > 0.01) {
        const s = std.math.lerp(0.4, 1, stars_s);
        const mx = 24.4;
        const my = 10.6;
        const stars = [_][3]f32{ .{ 25.5, 8, 1 }, .{ 23, 13.5, 0.7 } };
        for (stars) |st| {
            circle(ui, ox + (mx + (st[0] - mx) * s) * k, oy + (my + (st[1] - my) * s) * k, st[2] * s * k, faded(ink, stars_a));
        }
    }
}

/// A line from `from` to `to` units out from (16, 16) at angle `ang` (0 is up), `half` wide each
/// side, with round ends: as a filled outline.
fn capsule(out: *[14][2]f32, ang: f32, from: f32, to: f32, half: f32) void {
    const dx = @sin(ang);
    const dy = -@cos(ang);
    const a = [2]f32{ 16 + dx * from, 16 + dy * from };
    const b = [2]f32{ 16 + dx * to, 16 + dy * to };
    // The far end's half circle, then the near end's.
    for (0..7) |i| {
        const th = ang - std.math.pi / 2.0 + std.math.pi * @as(f32, @floatFromInt(i)) / 6.0;
        out[i] = .{ b[0] + half * @sin(th), b[1] - half * @cos(th) };
    }
    for (0..7) |i| {
        const th = ang + std.math.pi / 2.0 + std.math.pi * @as(f32, @floatFromInt(i)) / 6.0;
        out[7 + i] = .{ a[0] + half * @sin(th), a[1] - half * @cos(th) };
    }
}

// ── the undo ────────────────────────────────────────────────────────────────────────────────

/// The undo after Clear: the phone calculator's card (`zroid-tools/apps/calculator/src/screen.zig`)
/// in each look, at the top of the history column it cleared, with its text sized to the column.
/// Quiet: the column's own colour with a soft shadow, Undo as orange text, and the six seconds
/// as an orange line along the bottom; Glow the same, on its lighter card. Dot: a key-grey card in the mono type, a red Undo button,
/// and twelve red dots going out one each half second.
fn toast(ui: *Ui, app: *App, g: Geo, pal: *const theme.Palette) void {
    const now = ui.time();
    app.undo_btn = null;
    if (app.toast_at) |at| {
        if (now >= at + ms(toast_ms)) {
            app.toast_at = null;
            app.undo.clear();
            app.toast_t.set(ui, 0, 0);
        } else ui.request(.{ .at = at + ms(toast_ms) });
    }
    const a = app.toast_t.get(ui);
    if (a <= 0) return;
    const look = app.saved.settings.look;
    const dot = look == .dot;
    const accent = accentOf(look, pal);
    const tf: Face = if (dot) .mono else .text;
    const bf: Face = if (dot) .mono else .medium;
    const card_w = @max(g.tape.w - 16, 0);
    const pad_l: f32 = 14;
    const pad_r: f32 = if (dot) 8 else 4;
    const btn_pad: f32 = if (dot) 12 else 10;
    const bs = style(bf, 13);
    const bw = text.measure(ui.fonts, bs, "Undo");
    const btn_w = btn_pad + bw + btn_pad;
    // The title as big as the phone's proportions allow (13), smaller if the column is narrow.
    const room = card_w - pad_l - 8 - btn_w - pad_r;
    const title = style(tf, fitSize(ui, tf, "History cleared", 13, 10, room));
    const sub = style(tf, 11);
    const pad_t: f32 = 12;
    const pad_b: f32 = if (dot) 18 else 12;
    const words_h = lineOf(ui, title) + 2 + lineOf(ui, sub);
    const btn_h = 7 + lineOf(ui, bs) + 7;
    const inner_h = @max(words_h, btn_h);
    const panel: Rect = .{
        .x = g.tape.x + 8,
        .y = g.list.y + 4 - 8 * (1 - a),
        .w = card_w,
        .h = pad_t + inner_h + pad_b,
    };
    const br: Rect = .{ .x = panel.right() - pad_r - btn_w, .y = panel.y + pad_t + (inner_h - btn_h) / 2, .w = btn_w, .h = btn_h };

    var hovered = false;
    app.undo_btn = if (app.toast_at != null) br else null;
    if (app.toast_at != null) {
        const hb = ui.handle("undo", br);
        hovered = hb.hovered;
        if (clicked(ui, hb, br)) undoClear(app, ui);
    }

    element(ui, "toast");
    const radius: f32 = if (dot) 18 else 14;
    const exponent: f32 = if (dot) 4 else draw.circle_exponent;
    const shadow: draw.Shadow = .{ .dy = 8, .blur = 24, .color = Color.black.withAlpha((if (dot) @as(f32, 0.3) else 0.28) * a) };
    box(ui, panel, .{ .radius = radius, .exponent = exponent, .fill = faded(switch (look) {
        .quiet => pal.tape,
        .dot => pal.key,
        .glow => pal.sheet,
    }, a), .border = if (look == .glow) .{ .width = 1, .color = faded(pal.faint, a) } else .{} }, shadow);
    const ty = panel.y + pad_t + (inner_h - words_h) / 2;
    leftLine(ui, title, "History cleared", panel.x + pad_l, ty, null, faded(pal.ink, a));
    var n_buf: [32]u8 = undefined;
    const n_words = std.fmt.bufPrint(&n_buf, "{d} {s}", .{ app.toast_n, if (app.toast_n == 1) "sum" else "sums" }) catch "";
    leftLine(ui, sub, n_words, panel.x + pad_l, ty + lineOf(ui, title) + 2, null, faded(pal.ink, 0.6 * a));
    if (dot) {
        box(ui, br, .{ .radius = 10, .exponent = 4, .fill = faded(pal.eq, (if (hovered) @as(f32, 0.85) else 1) * a) }, null);
    } else if (hovered) {
        box(ui, br, .{ .radius = br.h / 2, .exponent = draw.circle_exponent, .fill = faded(accent, 0.12 * a) }, null);
    }
    leftLine(ui, bs, "Undo", br.x + btn_pad, br.y + (br.h - lineOf(ui, bs)) / 2, null, faded(if (dot) pal.eq_ink else accent, a));

    // The six seconds, counting down.
    const at = app.toast_at orelse return;
    if (dot) {
        // Twelve dots, one going out each half second.
        for (0..12) |k| {
            const out = now -| at >= ms(500) * (k + 1);
            circle(ui, panel.x + pad_l + 2 + @as(f32, @floatFromInt(k)) * 8, panel.bottom() - 8 - 2, 2, faded(if (out) pal.faint else pal.eq, a));
            if (!out) ui.request(.{ .at = at + ms(500) * (k + 1) });
        }
    } else {
        const gone = @as(f32, @floatFromInt(now -| at)) / @as(f32, @floatFromInt(ms(toast_ms)));
        ui.list.pushClip(panel) catch |e| ui.fail(e);
        // On Glow's framed card it stays between the round corners.
        const in: f32 = if (look == .glow) radius else 0;
        box(ui, .{ .x = panel.x + in, .y = panel.bottom() - 2, .w = (panel.w - 2 * in) * @max(1 - gone, 0), .h = 2 }, .{ .fill = faded(accent, a) }, null);
        ui.list.popClip() catch |e| ui.fail(e);
        ui.request(.frame);
    }
}

/// How far Clear's wipe has gone in this frame, from 0 (all there) to 1 (all gone); the undo's
/// goes from 1 back to 0. Null when none runs (and it ends one that is over).
fn wipeNow(app: *App, ui: *Ui) ?f32 {
    const w = app.wipe orelse return null;
    const x = ui.progress(.{ .length = ms(780), .curve = .linear }, w.at);
    if (x >= 1) {
        app.wipe = null;
        return null;
    }
    // CSS's ease-in-out, as the prototype's wipe.
    const eased = if (x < 0.5) 2 * x * x else 1 - (-2 * x + 2) * (-2 * x + 2) / 2;
    return if (w.back) 1 - eased else eased;
}

fn clearHistory(app: *App, ui: *Ui) void {
    const n = app.hist.items().len;
    if (n == 0) return;
    app.hist.moveTo(&app.undo);
    app.toast_n = n;
    app.toast_at = ui.eventTime();
    app.toast_t.set(ui, 1, 0);
    app.wipe = .{ .at = ui.eventTime(), .back = false };
    app.list_scroll = 0;
    app.save();
}

fn undoClear(app: *App, ui: *Ui) void {
    if (app.toast_at == null) return;
    // Before any sums worked out since.
    app.hist.putBefore(&app.undo) catch return;
    app.toast_at = null;
    app.toast_t.set(ui, 0, 0);
    // Back it comes the way it went.
    app.wipe = .{ .at = ui.eventTime(), .back = true };
    app.save();
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────

test "the keys sit in their columns, inside the window, none on another" {
    const g = Geo.of(sizeFor(.science), 14, .science);
    for (0..key_count) |i| {
        const c = g.cell(i);
        try std.testing.expect(c.x >= g.grid.x - 0.01 and c.right() <= g.grid.right() + 0.01);
        try std.testing.expect(c.y >= g.grid.y - 0.01 and c.bottom() <= g.grid.bottom() + 0.01);
        try std.testing.expect(g.face(i).w <= @min(c.w, c.h) + 0.01);
        for (0..i) |j| {
            const o = g.cell(j);
            const apart = c.x >= o.right() or o.x >= c.right() or c.y >= o.bottom() or o.y >= c.bottom();
            try std.testing.expect(apart);
        }
    }
    // The science keys are left of the rest, with the gap between.
    try std.testing.expect(g.cell(main_count + 2).right() + Geo.split <= g.cell(0).x);
    // Basic: the twenty keys alone, as big as with the science keys, in a narrower window.
    const b = Geo.of(sizeFor(.basic), 14, .basic);
    try std.testing.expect(!b.shows(main_count));
    try std.testing.expect(b.cell(0).x >= b.grid.x - 0.01 and b.cell(19).right() <= b.grid.right() + 0.01);
    try std.testing.expectApproxEqAbs(g.d, b.d, 1);
    // A wide window keeps the keys together at the right, under the sum's end.
    const w = Geo.of(.{ 1600, 470 }, 14, .basic);
    try std.testing.expect(w.col_w <= w.row_h * Geo.widest + 0.01);
    try std.testing.expectApproxEqAbs(w.main.right() - Geo.side, w.grid.right(), 0.01);
}

test "a bigger window keeps the keys' size and gives the room to the display" {
    for ([_]history.Keys{ .basic, .science }) |k| {
        const at = sizeFor(k);
        const g = Geo.of(at, 14, k);
        // As designed: the keys at their own size, filling the room beside the history column.
        try std.testing.expectEqual(@as(f32, Geo.cell_w), g.col_w);
        try std.testing.expectEqual(@as(f32, Geo.cell_h), g.row_h);
        try std.testing.expectEqual(@as(f32, 48), g.d);
        try std.testing.expectApproxEqAbs(g.main.x + Geo.side, g.grid.x, 0.01);
        try std.testing.expectApproxEqAbs(g.win.h - Geo.under, g.grid.bottom(), 0.01);
        try std.testing.expectApproxEqAbs(@as(f32, Geo.disp_h), g.grid.y, 0.01);
        // Bigger both ways: the same keys, still at the bottom; the display grows by all of it.
        const big = Geo.of(.{ at[0] + 300, at[1] + 200 }, 14, k);
        try std.testing.expectEqual(g.d, big.d);
        try std.testing.expectEqual(g.grid.w, big.grid.w);
        try std.testing.expectEqual(g.grid.h, big.grid.h);
        try std.testing.expectApproxEqAbs(big.win.h - Geo.under, big.grid.bottom(), 0.01);
        try std.testing.expectApproxEqAbs(g.disp.h + 200, big.disp.h, 0.01);
        try std.testing.expectApproxEqAbs(g.disp.w + 300, big.disp.w, 0.01);
        try std.testing.expectEqual(g.tape.w, big.tape.w);
        // At the smallest the window allows, the keys still keep their size.
        const small = Geo.of(minFor(k), 14, k);
        try std.testing.expectEqual(g.d, small.d);
        try std.testing.expect(small.disp.h >= Geo.disp_least - 18 - 0.01);
        // Only a window under that (one the compositor forces) shrinks them, and never past it.
        const tiny = Geo.of(.{ minFor(k)[0] - 100, minFor(k)[1] - 60 }, 14, k);
        try std.testing.expect(tiny.d < g.d);
        try std.testing.expect(tiny.grid.right() <= tiny.main.right() - Geo.side + 0.01);
        try std.testing.expect(tiny.grid.y >= Geo.disp_least - 0.01);
    }
}

test "typing names: sin, pi, e then exp, x for times" {
    var app: App = .init(std.testing.allocator);
    defer app.deinit();
    var h: zui.ui.testing.Harness = undefined;
    const fonts = fonts_mod.forTests();
    try h.init(std.testing.allocator, .{ .size = sizeFor(.science), .fonts = &fonts });
    defer h.deinit();
    const Play = struct {
        fn v(ui: *Ui, a: *App) void {
            view(ui, a, .{});
        }
    };
    app.paste("sin30+2x3+e+exp(1)+pi", 1);
    _ = try h.frame(Play.v, &app);
    var buf: [engine.max_shown]u8 = undefined;
    try std.testing.expectEqualStrings("sin(30+2×3+e+e^(1)+π", engine.show(app.saved.calc.sum(), &buf));
    app.queue(.enter, 2);
    _ = try h.frame(Play.v, &app);
    try std.testing.expect(app.saved.calc.done);
    try std.testing.expectEqual(@as(usize, 1), app.hist.items().len);
}

test "a bracket typed after a function's name is the function's own" {
    var app: App = .init(std.testing.allocator);
    defer app.deinit();
    var h: zui.ui.testing.Harness = undefined;
    const fonts = fonts_mod.forTests();
    try h.init(std.testing.allocator, .{ .size = sizeFor(.science), .fonts = &fonts });
    defer h.deinit();
    const Play = struct {
        fn v(ui: *Ui, a: *App) void {
            view(ui, a, .{});
        }
    };
    app.paste("sqrt(81)+sin((30))+2(3)", 1);
    _ = try h.frame(Play.v, &app);
    var buf: [engine.max_shown]u8 = undefined;
    try std.testing.expectEqualStrings("√(81)+sin((30))+2(3)", engine.show(app.saved.calc.sum(), &buf));
    try std.testing.expectEqual(@as(?f64, 15.5), app.saved.calc.value());
}
