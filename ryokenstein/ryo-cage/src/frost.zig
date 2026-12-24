//! Glass and haze: what lies below a surface, softened by the card.
//!
//! *Glass* lies under one surface, cut to its shape: a panel, a menu, the ground of a window. *Haze*
//! lies between all windows and an open pop-up: around the pop-up the rest of the screen gets out of
//! focus. How strong, and where, an app says (`ryo_frost_v1`); no number of the design is in here.
//!
//! A blur that reaches far is worked out small: what lies below is drawn once as it is, the card
//! halves that until the blur is only a few pixels wide, softens it in two passes, and draws it
//! large again. With ten bits for each colour and a grain finer than the eye sees, no steps show in it.
//!
//! The scene keeps the result and makes it again only when something below has changed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const paint = @import("paint.zig");
const card_mod = @import("card.zig");
const Card = card_mod.Card;
const Shot = card_mod.Shot;
const Error = card_mod.Error;
const gl = @import("gl.zig").gl;

/// What an app says about the glass of a surface. Lengths are in units.
pub const Frost = struct {
    /// Empty: none.
    shape: Rect = .{},
    radius: f32 = 0,
    exponent: f32 = 2,
    glass: Glass = .{},
    haze: ?Haze = null,

    pub const Haze = struct {
        blur: f32,
        /// So far around the glass.
        reach: f32,
        /// 0xAARRGGBB, not multiplied.
        color: u32,
    };
};

pub const Glass = struct {
    /// The sigma of the curve.
    blur: f32 = 0,
    saturation: f32 = 1,
    brightness: f32 = 1,
    /// How dark and how bright what lies below may be, before `brightness`.
    least: f32 = 0,
    most: f32 = 1,
    from: enum { below, desktop } = .below,
};

/// So many sigmas away nothing counts any more.
const far = 3;

/// The parts of the screen that show through glass at `area`.
pub fn reach(area: Rect, blur: f32, bounds: Rect) Rect {
    const by: i32 = @intFromFloat(@ceil(blur * far));
    return (Rect{ .x0 = area.x0 -| by, .y0 = area.y0 -| by, .x1 = area.x1 +| by, .y1 = area.y1 +| by }).intersect(bounds);
}

/// A picture that is only needed on the way.
pub const Pot = struct {
    texture: u32 = 0,
    framebuffer: u32 = 0,
    width: u32,
    height: u32,
    /// How often it is halved.
    halves: u5,
    busy: bool = true,
    /// The frame it was used in last.
    used: u64 = 0,
};

/// A part of the screen as it is, and all its halves.
pub const Ground = struct {
    pot: *Pot,
    /// Its first pixel on the screen.
    at: [2]i32,
};

/// The same, soft.
pub const Soft = struct {
    pot: *Pot,
    at: [2]i32,
    /// So many pixels of the screen it spans.
    span: [2]f32,
};

const Program = struct {
    id: u32 = 0,
    to_clip: i32 = 0,
    from: i32 = 0,
    size: i32 = 0,
    step: i32 = 0,
    sigma: i32 = 0,
    level: i32 = 0,
    treat: i32 = 0,
    bounds: i32 = 0,
    place: i32 = 0,
    tint: i32 = 0,
    maps: [1]i32 = @splat(0),
};

/// What the card needs for it.
pub const Kit = struct {
    gauss: Program = .{},
    glass: Program = .{},
    haze: Program = .{},
    pots: std.ArrayList(*Pot) = .empty,
    /// How often glass was made, for measuring.
    poured: u64 = 0,

    pub fn start(k: *Kit, card: *Card) Error!void {
        errdefer k.end(card);
        k.gauss = try find(card, gauss_fragment);
        k.glass = try find(card, glass_fragment);
        k.haze = try find(card, haze_fragment);
    }

    pub fn end(k: *Kit, card: *Card) void {
        for ([_]*Program{ &k.gauss, &k.glass, &k.haze }) |p| {
            if (p.id != 0) card.f.glDeleteProgram(p.id);
            p.* = .{};
        }
        while (k.pots.items.len > 0) k.drop(card, k.pots.items.len - 1);
        k.pots.clearAndFree(card.gpa);
    }

    fn find(card: *Card, fragment: [*:0]const u8) Error!Program {
        const f = &card.f;
        var p: Program = .{ .id = try card.link(fragment) };
        inline for (.{ "to_clip", "from", "size", "step", "sigma", "level", "treat", "bounds", "place", "tint" }) |name| @field(p, name) = f.glGetUniformLocation(p.id, name);
        f.glUseProgram(p.id);
        for ([_][*:0]const u8{"map0"}, &p.maps) |name, *to| to.* = f.glGetUniformLocation(p.id, name);
        for ([_][*:0]const u8{"picture"}, 0..) |name, i| {
            const at = f.glGetUniformLocation(p.id, name);
            if (at >= 0) f.glUniform1i(at, @intCast(i));
        }
        return p;
    }

    // ── pots ─────────────────────────────────────────────────────────────────────────────────

    fn borrow(k: *Kit, card: *Card, width: u32, height: u32, halves: u5) Error!*Pot {
        for (k.pots.items) |pot| if (!pot.busy and pot.width == width and pot.height == height and pot.halves == halves) {
            pot.busy = true;
            return pot;
        };
        if (width == 0 or height == 0 or @max(width, height) > card.max_side) return error.Refused;
        const f = &card.f;
        const pot = try card.gpa.create(Pot);
        pot.* = .{ .width = width, .height = height, .halves = halves };
        errdefer card.gpa.destroy(pot);
        try k.pots.append(card.gpa, pot);
        errdefer _ = k.pots.pop();
        f.glGenTextures(1, &pot.texture);
        errdefer f.glDeleteTextures(1, &pot.texture);
        f.glBindTexture(gl.texture_2d, pot.texture);
        for ([_]u32{ gl.wrap_s, gl.wrap_t }) |w| f.glTexParameteri(gl.texture_2d, w, gl.clamp_to_edge);
        f.glTexParameteri(gl.texture_2d, gl.mag_filter, gl.linear);
        f.glTexParameteri(gl.texture_2d, gl.min_filter, if (halves > 0) gl.linear_mipmap_nearest else gl.linear);
        f.glTexStorage2D(gl.texture_2d, @as(i32, halves) + 1, gl.rgb10_a2, @intCast(width), @intCast(height));
        f.glGenFramebuffers(1, &pot.framebuffer);
        errdefer f.glDeleteFramebuffers(1, &pot.framebuffer);
        f.glBindFramebuffer(gl.framebuffer, pot.framebuffer);
        f.glFramebufferTexture2D(gl.framebuffer, gl.color_attachment, gl.texture_2d, pot.texture, 0);
        const good = f.glCheckFramebufferStatus(gl.framebuffer) == gl.framebuffer_complete;
        if (f.glGetError() != 0 or !good) return error.Refused;
        return pot;
    }

    pub fn giveBack(_: *Kit, card: *Card, pot: *Pot) void {
        pot.busy = false;
        pot.used = card.frame;
    }

    fn drop(k: *Kit, card: *Card, i: usize) void {
        const pot = k.pots.swapRemove(i);
        card.f.glDeleteTextures(1, &pot.texture);
        card.f.glDeleteFramebuffers(1, &pot.framebuffer);
        card.gpa.destroy(pot);
    }

    /// Lets go of those nobody needed for some frames, or of all that nobody needs now.
    pub fn sweep(k: *Kit, card: *Card, all: bool) void {
        var i = k.pots.items.len;
        while (i > 0) {
            i -= 1;
            const pot = k.pots.items[i];
            if (!pot.busy and (all or card.frame > pot.used + 3)) k.drop(card, i);
        }
    }

    pub fn idle(k: *const Kit) bool {
        for (k.pots.items) |pot| if (!pot.busy) return true;
        return false;
    }

    // ── the steps ────────────────────────────────────────────────────────────────────────────

    /// How often to halve for a blur, so that a few pixels are left of it.
    pub fn halvesFor(blur: f32) u5 {
        var n: u5 = 0;
        while (n < 6 and blur / @as(f32, @floatFromInt(@as(u32, 2) << n)) >= 2.2) n += 1;
        return n;
    }

    /// Draws what `list` shows in `area` of the screen, and halves it that often.
    pub fn ground(k: *Kit, card: *Card, list: *const paint.List, area: Rect, bounds: Rect, background: u32, halves: u5) Error!Ground {
        const f = &card.f;
        const step = @as(i32, 1) << halves;
        const w = @divFloor(area.width() + step - 1, step) * step;
        const h = @divFloor(area.height() + step - 1, step) * step;
        const pot = try k.borrow(card, @intCast(w), @intCast(h), halves);
        errdefer k.giveBack(card, pot);
        try card.drawAll(pot.framebuffer, pot.width, pot.height, list, area, background);
        // Past the end of the screen its last pixels go on: darkness from there would creep in.
        const right = bounds.x1 - area.x0;
        const low = bounds.y1 - area.y0;
        if (right < w) try k.goOn(card, pot, .of(right - 1, 0, 1, h), .of(right, 0, w - right, h));
        if (low < h) try k.goOn(card, pot, .of(0, low - 1, w, 1), .of(0, low, w, h - low));
        if (halves > 0) {
            f.glBindTexture(gl.texture_2d, pot.texture);
            f.glGenerateMipmap(gl.texture_2d);
        }
        return .{ .pot = pot, .at = .{ area.x0, area.y0 } };
    }

    /// Fills a part of a picture with a line of it. By way of another picture: OpenGL ES copies nothing
    /// within one. NVIDIA's driver does it all the same, Mesa's says no.
    fn goOn(k: *Kit, card: *Card, pot: *Pot, line: Rect, to: Rect) Error!void {
        const f = &card.f;
        const between = try k.borrow(card, @intCast(line.width()), @intCast(line.height()), 0);
        defer k.giveBack(card, between);
        f.glBindFramebuffer(gl.read_framebuffer, pot.framebuffer);
        f.glBindFramebuffer(gl.draw_framebuffer, between.framebuffer);
        f.glBlitFramebuffer(line.x0, line.y0, line.x1, line.y1, 0, 0, line.width(), line.height(), gl.color_buffer, gl.nearest);
        f.glBindFramebuffer(gl.read_framebuffer, between.framebuffer);
        f.glBindFramebuffer(gl.draw_framebuffer, pot.framebuffer);
        f.glBlitFramebuffer(0, 0, line.width(), line.height(), to.x0, to.y0, to.x1, to.y1, gl.color_buffer, gl.nearest);
        f.glBindFramebuffer(gl.framebuffer, pot.framebuffer);
        if (f.glGetError() != 0) return error.Refused;
    }

    /// Softens it. The ground must have been halved often enough.
    pub fn soften(k: *Kit, card: *Card, g: Ground, blur: f32) Error!Soft {
        const f = &card.f;
        const n = @min(halvesFor(blur), g.pot.halves);
        const per: f32 = @floatFromInt(@as(u32, 1) << n);
        const w = g.pot.width >> n;
        const h = g.pot.height >> n;
        // Halving it and drawing it large again soften it a little already.
        const done: f32 = if (n == 0) 0 else (per * per - 1) / 12 + per * per / 6;
        const sigma = @sqrt(@max(0.01, blur * blur - done)) / per;
        const half = try k.borrow(card, w, h, 0);
        defer k.giveBack(card, half);
        const out = try k.borrow(card, w, h, 0);
        errdefer k.giveBack(card, out);
        f.glDisable(gl.blend);
        const p = &k.gauss;
        for ([_]*Pot{ g.pot, half }, [_]*Pot{ half, out }, 0..) |from, to, i| {
            k.aim(card, p, to.framebuffer, w, h, .{ 0, 0 });
            f.glBindTexture(gl.texture_2d, from.texture);
            f.glUniform2f(p.size, @floatFromInt(w), @floatFromInt(h));
            f.glUniform2f(p.step, if (i == 0) 1 / @as(f32, @floatFromInt(w)) else 0, if (i == 1) 1 / @as(f32, @floatFromInt(h)) else 0);
            f.glUniform1f(p.sigma, sigma);
            f.glUniform1f(p.level, if (i == 0) @floatFromInt(n) else 0);
            f.glDrawArrays(gl.triangles, 0, 6);
        }
        return .{ .pot = out, .at = g.at, .span = .{ @floatFromInt(g.pot.width), @floatFromInt(g.pot.height) } };
    }

    /// Draws the soft picture as glass into a shot of `area`.
    pub fn pour(k: *Kit, card: *Card, soft: Soft, into: *Shot, area: Rect, glass: *const Glass) void {
        const f = &card.f;
        const p = &k.glass;
        k.poured += 1;
        into.area = area;
        into.frame = area;
        f.glDisable(gl.blend);
        k.aim(card, p, into.framebuffer, into.width, into.height, .{ area.x0, area.y0 });
        f.glBindTexture(gl.texture_2d, soft.pot.texture);
        map(card, p.maps[0], soft.at, soft.span);
        f.glUniform2f(p.treat, glass.saturation, glass.brightness);
        f.glUniform2f(p.bounds, glass.least, glass.most);
        f.glDrawArrays(gl.triangles, 0, 6);
        _ = f.glGetError();
    }

    /// Haze, in pixels: around this rectangle, so strong right beside it, and nothing so far away.
    pub const Fog = struct { place: [4]f32, reach: f32, blur: f32, color: u32 };

    /// Draws the whole screen with haze. Every pixel has a blur of its own, first sideways, then down: it
    /// gets sharp little by little, and nothing sharp shows through something soft.
    pub fn fog(k: *Kit, card: *Card, g: Ground, into: *Shot, how: *const Fog) Error!void {
        const f = &card.f;
        const p = &k.haze;
        const half = try k.borrow(card, into.width, into.height, 0);
        defer k.giveBack(card, half);
        f.glDisable(gl.blend);
        const r = how.place;
        for ([_]u32{ half.framebuffer, into.framebuffer }, [_]*Pot{ g.pot, half }, 0..) |to, from, i| {
            k.aim(card, p, to, into.width, into.height, .{ 0, 0 });
            f.glBindTexture(gl.texture_2d, from.texture);
            map(card, p.maps[0], .{ 0, 0 }, .{ @floatFromInt(from.width), @floatFromInt(from.height) });
            f.glUniform2f(p.step, if (i == 0) 1 / @as(f32, @floatFromInt(from.width)) else 0, if (i == 1) 1 / @as(f32, @floatFromInt(from.height)) else 0);
            f.glUniform1f(p.sigma, how.blur);
            f.glUniform1f(p.level, @max(1, how.reach));
            f.glUniform4f(p.place, r[0] + r[2] / 2, r[1] + r[3] / 2, r[2] / 2, r[3] / 2);
            f.glUniform4f(p.tint, channel(how.color, 16), channel(how.color, 8), channel(how.color, 0), if (i == 0) -1 else channel(how.color, 24));
            f.glDrawArrays(gl.triangles, 0, 6);
        }
        _ = f.glGetError();
    }

    fn channel(color: u32, shift: u5) f32 {
        return @as(f32, @floatFromInt(color >> shift & 0xff)) / 255;
    }

    /// From a place on the screen to one in a picture.
    fn map(card: *Card, to: i32, at: [2]i32, span: [2]f32) void {
        card.f.glUniform4f(to, 1 / span[0], 1 / span[1], -@as(f32, @floatFromInt(at[0])) / span[0], -@as(f32, @floatFromInt(at[1])) / span[1]);
    }

    /// All of a framebuffer is drawn next, with this program. Its first pixel is this one of the screen.
    fn aim(_: *Kit, card: *Card, p: *const Program, framebuffer: u32, width: u32, height: u32, from: [2]i32) void {
        const f = &card.f;
        const w: f32 = @floatFromInt(width);
        const h: f32 = @floatFromInt(height);
        card.aim(framebuffer, width, height, 0, 0);
        f.glUseProgram(p.id);
        f.glUniform4f(p.to_clip, 2 / w, 2 / h, -1, -1);
        f.glUniform2f(p.from, @floatFromInt(from[0]), @floatFromInt(from[1]));
        const x = [2]f32{ 0, w };
        const y = [2]f32{ 0, h };
        var points: [6][2]f32 = undefined;
        for (&points, [_]usize{ 0, 1, 2, 2, 1, 3 }) |*to, i| to.* = .{ x[i & 1], y[i >> 1] };
        f.glBufferData(gl.array_buffer, @sizeOf(@TypeOf(points)), &points, gl.stream_draw);
    }
};

// Two pixels with each look: between them, where the mix of both is right.
const gauss_fragment =
    \\#version 300 es
    \\precision highp float;
    \\uniform sampler2D picture;
    \\uniform vec2 size;
    \\uniform vec2 step;
    \\uniform float sigma;
    \\uniform float level;
    \\out vec4 color;
    \\void main() {
    \\  vec2 at = gl_FragCoord.xy / size;
    \\  vec3 sum = textureLod(picture, at, level).rgb;
    \\  float all_of = 1.0;
    \\  int most = int(ceil(sigma * 3.0));
    \\  for (int i = 1; i <= most; i += 2) {
    \\    float a = float(i);
    \\    float b = a + 1.0;
    \\    float wa = exp(-a * a / (2.0 * sigma * sigma));
    \\    float wb = exp(-b * b / (2.0 * sigma * sigma));
    \\    vec2 by = step * (a * wa + b * wb) / (wa + wb);
    \\    sum += (textureLod(picture, at + by, level).rgb + textureLod(picture, at - by, level).rgb) * (wa + wb);
    \\    all_of += 2.0 * (wa + wb);
    \\  }
    \\  color = vec4(sum / all_of, 1.0);
    \\}
;

// The grain is always the same at the same place of the screen. Its strength is in steps of the screen's colours.
const grain =
    \\#version 300 es
    \\precision highp float;
    \\precision highp int;
    \\uniform vec2 from;
    \\out vec4 color;
    \\vec4 grained(vec3 c, vec2 p, float strength) {
    \\  uint h = uint(p.x) * 0x9e3779b1u + uint(p.y) * 0x85ebca77u;
    \\  h ^= h >> 15u; h *= 0x2c1b3c6du; h ^= h >> 12u; h *= 0x297a2d39u; h ^= h >> 15u;
    \\  float n = float(h & 0xffffu) / 65535.0 + float(h >> 16u) / 65535.0 - 1.0;
    \\  return vec4(clamp(c + n * strength / 255.0, 0.0, 1.0), 1.0);
    \\}
    \\
;

const glass_fragment = grain ++
    \\uniform sampler2D picture;
    \\uniform vec4 map0;
    \\uniform vec2 treat;
    \\uniform vec2 bounds;
    \\float held(float v, float most) {
    \\  float from = most * 0.55;
    \\  float room = most - from;
    \\  return v <= from ? v : from + room * (1.0 - exp((from - v) / room));
    \\}
    \\void main() {
    \\  vec2 p = gl_FragCoord.xy + from;
    \\  vec3 c = texture(picture, p * map0.xy + map0.zw).rgb;
    \\  float grey = dot(c, vec3(0.213, 0.715, 0.072));
    \\  c = clamp(grey + (c - grey) * treat.x, 0.0, 1.0);
    \\  if (bounds.y < 1.0) c *= held(grey, bounds.y) / max(grey, 0.0001);
    \\  if (bounds.x > 0.0) c = min(c + 1.0 - held(1.0 - grey, 1.0 - bounds.x) - grey, 1.0);
    \\  c *= treat.y;
    \\  // An app lays its colour over glass, and a third or half of the grain is left: that must still be a step.
    \\  color = grained(c, p, 2.5);
    \\}
;

// `place` is the middle and half the size of the pop-up, `level` how far the haze reaches. The first of
// the two passes has a tint below 0. Its colour comes with the second.
const haze_fragment = grain ++
    \\uniform sampler2D picture;
    \\uniform vec4 map0;
    \\uniform vec4 place;
    \\uniform vec4 tint;
    \\uniform vec2 step;
    \\uniform float sigma;
    \\uniform float level;
    \\void main() {
    \\  vec2 p = gl_FragCoord.xy + from;
    \\  vec2 at = p * map0.xy + map0.zw;
    \\  float t = min(length(max(abs(p - place.xy) - place.zw, 0.0)) / level, 1.0);
    \\  float much = 1.0 - t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
    \\  float s = sigma * much;
    \\  vec3 c = textureLod(picture, at, 0.0).rgb;
    \\  if (s > 0.3) {
    \\    float all_of = 1.0;
    \\    int most = int(ceil(s * 3.0));
    \\    for (int i = 1; i <= most; i += 2) {
    \\      float a = float(i);
    \\      float b = a + 1.0;
    \\      float wa = exp(-a * a / (2.0 * s * s));
    \\      float wb = exp(-b * b / (2.0 * s * s));
    \\      vec2 by = step * (a * wa + b * wb) / (wa + wb);
    \\      c += (textureLod(picture, at + by, 0.0).rgb + textureLod(picture, at - by, 0.0).rgb) * (wa + wb);
    \\      all_of += 2.0 * (wa + wb);
    \\    }
    \\    c /= all_of;
    \\  }
    \\  if (tint.a < 0.0 || much == 0.0) color = vec4(c, 1.0);
    \\  else color = grained(mix(c, tint.rgb, tint.a * much), p, 1.0);
    \\}
;

test "a blur is halved until a few pixels are left of it" {
    const t = std.testing;
    try t.expectEqual(@as(u5, 0), Kit.halvesFor(0));
    try t.expectEqual(@as(u5, 1), Kit.halvesFor(5));
    try t.expectEqual(@as(u5, 2), Kit.halvesFor(12));
    try t.expectEqual(@as(u5, 4), Kit.halvesFor(52));
    try t.expectEqual(@as(u5, 5), Kit.halvesFor(84));
    try t.expectEqual(@as(u5, 6), Kit.halvesFor(1000));
    try t.expectEqual(Rect.of(0, 40, 80, 20), reach(.of(20, 70, 30, 20), 10, .of(0, 0, 100, 60)));
}
