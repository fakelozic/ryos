//! The zoom keys on real layouts: keymaps compiled from the system's xkb data, sent by zui's
//! scripted seat compositor, read by zui's seat, handed to glance. Without libxkbcommon or its
//! data the layout tests skip and say why; the US positions are tested without either.

const std = @import("std");
const zui = @import("zui");
const glance = @import("main.zig");
const decode = @import("decode.zig");
const loader = @import("loader.zig");
const files_mod = @import("files.zig");

const input = zui.input;
const surface = zui.surface;
const testing = std.testing;
const gpa = testing.allocator;
const zoomKey = glance.zoomKey;

const shift = input.keys.mask.shift;
/// Mod5: AltGr in the standard keymaps.
const altgr = 1 << 7;

/// A keyboard with layout `names` (null: no keymap, so positional), focus on a surface.
const Board = struct {
    h: input.testing.Harness = .{},
    keymap: []u8 = &.{},

    fn start(b: *Board, names: ?input.testing.RuleNames, options: input.Options) !void {
        b.* = .{};
        if (names) |n| {
            b.keymap = try input.testing.keymapNamesOrSkip(gpa, n);
            b.h.comp.keymap = .{ .bytes = b.keymap };
        }
        errdefer gpa.free(b.keymap);
        try b.h.start(options);
        const s = try b.h.surface();
        try b.post(.{ .enter = .{ .serial = 1, .surface = s, .keys = .{ .bytes = "" } } });
        _ = try b.h.pump(0);
    }
    fn stop(b: *Board) void {
        b.h.finish() catch {};
        gpa.free(b.keymap);
    }
    fn post(b: *Board, e: zui.wl.protocol.wl_keyboard.Event) !void {
        try b.h.send(input.testing.Compositor.postKeyboard, .{e});
    }
    /// Key `code` pressed and let go with modifiers `mods` held; the press.
    fn press(b: *Board, code: u32, mods: u32) !input.KeyEvent {
        try b.post(.{ .modifiers = .{ .serial = 2, .mods_depressed = mods, .mods_latched = 0, .mods_locked = 0, .group = 0 } });
        try b.post(.{ .key = .{ .serial = 3, .time = 0, .key = code, .state = 1 } });
        var down: ?input.KeyEvent = null;
        for (try b.h.pump(0)) |e| if (e == .key) {
            down = e.key;
        };
        try b.post(.{ .key = .{ .serial = 4, .time = 0, .key = code, .state = 0 } });
        try b.post(.{ .modifiers = .{ .serial = 5, .mods_depressed = 0, .mods_latched = 0, .mods_locked = 0, .group = 0 } });
        _ = try b.h.pump(0);
        return down orelse error.NoKey;
    }
    /// The key and modifiers that type `text` (the first found, plain before Shift).
    fn find(b: *Board, text: []const u8) !?struct { u32, u32 } {
        for ([_]u32{ 0, shift }) |mods| for (1..89) |code| {
            if (keypad(@intCast(code))) continue;
            const e = try b.press(@intCast(code), mods);
            if (std.mem.eql(u8, e.text(), text)) return .{ @intCast(code), mods };
        };
        return null;
    }
};

fn keypad(code: u32) bool {
    return code >= 71 and code <= 83 or code == 55;
}

const layouts = [_]input.testing.RuleNames{
    .{ .layout = "us" },        .{ .layout = "gb" },        .{ .layout = "de" },
    .{ .layout = "ch" },        .{ .layout = "at" },        .{ .layout = "se" },
    .{ .layout = "no" },        .{ .layout = "dk" },        .{ .layout = "fi" },
    .{ .layout = "es" },        .{ .layout = "latam" },     .{ .layout = "it" },
    .{ .layout = "pt" },        .{ .layout = "br" },        .{ .layout = "fr" },
    .{ .layout = "be" },        .{ .layout = "cz" },        .{ .layout = "sk" },
    .{ .layout = "pl" },        .{ .layout = "hu" },        .{ .layout = "tr" },
    .{ .layout = "jp" },        .{ .layout = "ru" },        .{ .layout = "us,ru" },
    .{ .layout = "us", .variant = "dvorak" }, .{ .layout = "us", .variant = "colemak" },
    .{ .layout = "fr", .variant = "bepo" },
};

test "on every layout, every key that types + zooms in and every key that types - zooms out" {
    for (layouts) |names| {
        var b: Board = undefined;
        try b.start(names, .{});
        defer b.stop();
        try testing.expectEqual(input.Mode.xkb, b.h.seat.keyMode());
        var plus: usize = 0;
        var minus: usize = 0;
        for ([_]u32{ 0, shift, altgr }) |mods| for (1..89) |code_| {
            const code: u32 = @intCast(code_);
            const e = try b.press(code, mods);
            const got = zoomKey(&e);
            const text = e.text();
            const want: @TypeOf(got) = if (keypad(code) and e.key == .kp_plus) .in else if (keypad(code) and e.key == .kp_minus) .out else if (std.mem.eql(u8, text, "+")) .in else if (std.mem.eql(u8, text, "-")) .out else if (std.mem.eql(u8, text, "=") and mods & shift == 0) .in else if (std.mem.eql(u8, text, "_") and e.key == .minus) .out else null;
            if (got != want) {
                std.debug.print("{s}({s}) key {d} mods {x} types \"{s}\" (sym {x}): zooms {any}, wanted {any}\n", .{ names.layout.?, names.variant.?, code, mods, text, e.sym, got, want });
                return error.WrongZoom;
            }
            plus += @intFromBool(std.mem.eql(u8, text, "+") and !keypad(code));
            minus += @intFromBool(std.mem.eql(u8, text, "-") and !keypad(code));
        };
        // Each layout really has both signs off the keypad, so the loop above tested them.
        if (plus == 0 or minus == 0) {
            std.debug.print("{s}({s}): {d} keys type +, {d} type -\n", .{ names.layout.?, names.variant.?, plus, minus });
            return error.NoSigns;
        }
    }
}

test "digits keep their positions: 0 and 1 work where they need Shift, and Shift+0 typing = doesn't zoom" {
    for (layouts) |names| {
        var b: Board = undefined;
        try b.start(names, .{});
        defer b.stop();
        for ([_]u32{ 0, shift }) |mods| for ([_]input.Key{ .digit_0, .digit_1 }) |key| {
            const e = try b.press(key.code(), mods);
            if (zoomKey(&e) != null and !std.mem.eql(u8, e.text(), "+") and !std.mem.eql(u8, e.text(), "-")) {
                std.debug.print("{s}: {t} with mods {x} types \"{s}\" and zooms\n", .{ names.layout.?, key, mods, e.text() });
                return error.DigitZooms;
            }
        };
    }
}

test "without a keysym the keys go by their US positions" {
    // A keymap but no libxkbcommon on this machine, no keymap from the compositor, and a seat
    // that never loads the library.
    const Gone = struct {
        fn load(why: []u8) ?*const input.xkb.Api {
            @memcpy(why[0..8], "missing\x00");
            return null;
        }
    };
    const us = try input.testing.keymapOrSkip(gpa, "us");
    defer gpa.free(us);
    for ([_]struct { ?[]const u8, input.Options }{
        .{ us, .{ .load_xkb = Gone.load } },
        .{ null, .{} },
        .{ null, .{ .xkb = false } },
    }) |case| {
        var b: Board = .{};
        if (case[0]) |map| b.h.comp.keymap = .{ .bytes = map };
        try b.h.start(case[1]);
        try b.post(.{ .enter = .{ .serial = 1, .surface = try b.h.surface(), .keys = .{ .bytes = "" } } });
        _ = try b.h.pump(0);
        defer b.h.finish() catch {};
        try testing.expectEqual(input.Mode.positional, b.h.seat.keyMode());
        for ([_]u32{ 0, shift }) |mods| {
            try testing.expectEqual(.in, zoomKey(&try b.press(input.Key.equal.code(), mods)).?);
            try testing.expectEqual(.out, zoomKey(&try b.press(input.Key.minus.code(), mods)).?);
            try testing.expectEqual(.in, zoomKey(&try b.press(input.Key.kp_plus.code(), mods)).?);
            try testing.expectEqual(.out, zoomKey(&try b.press(input.Key.kp_minus.code(), mods)).?);
            try testing.expect(zoomKey(&try b.press(input.Key.right_bracket.code(), mods)) == null);
            try testing.expect(zoomKey(&try b.press(input.Key.slash.code(), mods)) == null);
            try testing.expect(zoomKey(&try b.press(input.Key.digit_0.code(), mods)) == null);
        }
    }
}

/// glance's own window, with a 400 × 300 picture in a 200 × 150 window, on a scripted compositor.
const Viewer = struct {
    comp: surface.testing.Compositor = .{},
    display: surface.Display = undefined,
    seat: input.Seat = undefined,
    fonts: zui.text.Fonts = .{},
    cache: zui.text.GlyphCache = undefined,
    renderer: zui.text.Renderer = undefined,
    files: files_mod.Files = undefined,
    load: loader.Loader = undefined,
    app: glance.App = undefined,
    loop: surface.Loop = undefined,

    fn init(v: *Viewer) !void {
        v.* = .{};
        v.cache = try .init(gpa, .{});
        v.renderer = .{ .fonts = &v.fonts, .cache = &v.cache };
        v.files = .init();
        try v.files.paths.append(v.files.arena.allocator(), "picture.png");
        v.load = try .init(v.files.paths.items);
        try v.display.initConn(try v.comp.start());
        try v.seat.init(&v.display.conn, &v.display.globals, .{ .xkb = false });
        v.app = .{ .display = &v.display, .seat = &v.seat, .renderer = &v.renderer, .fonts = &v.fonts, .files = &v.files, .loader = &v.load };
        const pixels = try decode.pages.alloc(u32, 400 * 300);
        @memset(pixels, 0xff808080);
        const frames = try decode.pages.alloc(decode.Frame, 1);
        frames[0] = .{ .pixels = pixels };
        const picture: decode.Picture = .{ .width = 400, .height = 300, .frames = frames, .solid = true };
        v.app.pic = .{ .picture = picture, .pyramid = try .init(pixels, 400, 300, true) };
        try v.app.window.init(&v.display, .{ .size = .{ 200, 150 }, .surface = .{ .format = .argb8888 } });
        v.loop = .init(&v.display.conn);
        for (0..4) |_| {
            try v.comp.sync(&v.display.conn);
            try v.loop.dispatch(&v.app);
            try v.app.update(&v.loop);
        }
        try testing.expectApproxEqAbs(0.5, v.app.view.s, 1e-9);
    }
    fn deinit(v: *Viewer) void {
        if (v.app.pic) |*p| p.deinit();
        decode.pages.free(v.app.base);
        decode.pages.free(v.app.old);
        v.app.window.deinit();
        v.seat.deinit();
        v.display.deinit();
        v.comp.join() catch {};
        v.cache.deinit();
        v.files.deinit();
        v.load.work.close();
        v.load.done.close();
    }
};

test "glance zooms with the keys printed + and -, with or without Ctrl, and 0 and 1 still fit and show 100 %" {
    const Case = struct { names: input.testing.RuleNames, plus: []const u8 = "+", minus: []const u8 = "-" };
    for ([_]Case{
        .{ .names = .{ .layout = "us" } },
        .{ .names = .{ .layout = "us" }, .plus = "=", .minus = "_" },
        .{ .names = .{ .layout = "de" } },
        .{ .names = .{ .layout = "se" } },
        .{ .names = .{ .layout = "es" } },
        .{ .names = .{ .layout = "fr" } },
        .{ .names = .{ .layout = "fr" }, .plus = "=" },
    }) |case| {
        var b: Board = undefined;
        try b.start(case.names, .{});
        defer b.stop();
        var v: Viewer = undefined;
        try v.init();
        defer v.deinit();
        const plus = (try b.find(case.plus)).?;
        const minus = (try b.find(case.minus)).?;
        try v.app.key(&try b.press(plus[0], plus[1]));
        try testing.expectApproxEqAbs(0.625, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(plus[0], plus[1]));
        try testing.expectApproxEqAbs(0.78125, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(minus[0], minus[1]));
        try testing.expectApproxEqAbs(0.625, v.app.view.s, 1e-9);
        // Ctrl with them zooms too, as in a browser.
        try v.app.key(&try b.press(plus[0], plus[1] | input.keys.mask.control));
        try testing.expectApproxEqAbs(0.78125, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(minus[0], minus[1] | input.keys.mask.control));
        try testing.expectApproxEqAbs(0.625, v.app.view.s, 1e-9);
        // 1 and 0 by position, Shift or not (French needs it for the digits).
        try v.app.key(&try b.press(input.Key.digit_1.code(), 0));
        try testing.expectApproxEqAbs(1, v.app.view.s, 1e-9);
        // Ctrl+0 fits, as 0 does.
        try v.app.key(&try b.press(input.Key.digit_0.code(), input.keys.mask.control));
        try testing.expectApproxEqAbs(0.5, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(input.Key.digit_1.code(), 0));
        try testing.expectApproxEqAbs(1, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(input.Key.digit_0.code(), shift));
        try testing.expectApproxEqAbs(0.5, v.app.view.s, 1e-9);
        // The keypad, whatever the layout.
        try v.app.key(&try b.press(input.Key.kp_plus.code(), 0));
        try testing.expectApproxEqAbs(0.625, v.app.view.s, 1e-9);
        try v.app.key(&try b.press(input.Key.kp_minus.code(), 0));
        try testing.expectApproxEqAbs(0.5, v.app.view.s, 1e-9);
        try testing.expect(!v.app.closing);
    }
}
