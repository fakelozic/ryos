//! Drawing with the graphics card.
//!
//! The painter makes the same plan as for the processor: which part of the screen comes from which
//! picture. Here the card does it, as rectangles with a picture on them. The card draws into a
//! *canvas* the screen can show as it is, so nothing is copied. It works on its own while we go on;
//! the *fence* of a frame tells when it is done.
//!
//! Pictures of apps come two ways: as memory (we keep a copy and send the card what changed), or as
//! a picture that is in the card already (a dmabuf: Firefox, games, videos). The second kind is
//! never copied, so the app gets it back only when the card has finished with it.
//!
//! The card can crash under a bad app and lose all it had. Then everything is made again
//! (`restart`): `Texture.generation` tells what is from before.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const gl_mod = @import("gl.zig");
const egl = gl_mod.egl;
const gl = gl_mod.gl;
const Handle = gl_mod.Handle;
const drm = @import("drm.zig");
const sync = @import("sync.zig");
const paint = @import("paint.zig");
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const objects = @import("objects.zig");
const Image = @import("cursor.zig").Image;
const Kit = @import("frost.zig").Kit;

pub const Error = error{ NoDriver, Refused, Lost, OutOfMemory };

/// "No modifier is known": the driver finds out by itself.
pub const unknown_modifier = 0x00ffffffffffffff;

/// The kinds of pictures apps may hand over. The names are the kernel's: the four letters say
/// which colour is where. Others (video formats) are left to the apps to turn into these.
const known = [_]struct { fourcc: u32, solid: bool }{
    .{ .fourcc = code("AR24"), .solid = false }, .{ .fourcc = code("XR24"), .solid = true },
    .{ .fourcc = code("AB24"), .solid = false }, .{ .fourcc = code("XB24"), .solid = true },
    .{ .fourcc = code("AR30"), .solid = false }, .{ .fourcc = code("XR30"), .solid = true },
    .{ .fourcc = code("AB30"), .solid = false }, .{ .fourcc = code("XB30"), .solid = true },
    .{ .fourcc = code("AB4H"), .solid = false }, .{ .fourcc = code("XB4H"), .solid = true },
    .{ .fourcc = code("RG16"), .solid = true },
};

fn code(comptime name: *const [4]u8) u32 {
    return std.mem.readInt(u32, name, .little);
}

/// Null for a format we don't take.
pub fn isSolid(fourcc: u32) ?bool {
    for (known) |k| if (k.fourcc == fourcc) return k.solid;
    return null;
}

pub const Format = struct { fourcc: u32, modifier: u64 };

/// A picture in the card's memory, as other programs and the screen know it.
pub const Planes = struct {
    width: u32,
    height: u32,
    fourcc: u32,
    modifier: u64,
    count: usize = 0,
    fds: [4]sys.fd_t = @splat(-1),
    offsets: [4]u32 = @splat(0),
    strides: [4]u32 = @splat(0),

    pub fn close(b: *Planes) void {
        for (&b.fds) |*fd| {
            if (fd.* >= 0) sys.close(fd.*);
            fd.* = -1;
        }
    }
};

/// A picture the card can draw with.
pub const Texture = struct {
    id: u32 = 0,
    image: Handle = null,
    /// The `Card.generation` it is from. 0: never made.
    generation: u32 = 0,
    /// The last filter set on it.
    filter: Filter = .sharp,
};

pub const Filter = enum { sharp, smooth, small };

/// A whole window drawn into a picture of its own, to be moved, stretched and faded as one.
pub const Shot = struct {
    card: *Card,
    texture: Texture = .{},
    framebuffer: u32 = 0,
    width: u32,
    height: u32,
    /// It has smaller copies of itself, so it can be drawn small.
    small: bool,
    /// What it shows, in pixels of the screen as the window lay there.
    area: Rect = .{},
    /// The window in it, without its shadow.
    frame: Rect = .{},

    pub fn deinit(s: *Shot) void {
        const card = s.card;
        card.shots -= 1;
        if (s.usable()) card.f.glDeleteFramebuffers(1, &s.framebuffer);
        card.drop(&s.texture);
        s.* = undefined;
    }

    /// False once the card crashed: it is empty then.
    pub fn usable(s: *const Shot) bool {
        return s.texture.generation == s.card.generation;
    }
};

/// Where the numbers of one of the card's programs go.
const Program = struct {
    id: u32 = 0,
    to_clip: i32 = 0,
    from: i32 = 0,
    across: i32 = 0,
    down: i32 = 0,
    limits: i32 = 0,
    box: i32 = 0,
    shape: i32 = 0,
};

/// Something the card draws in: a picture the screen can show, or one only we read.
pub const Canvas = struct {
    bo: Handle = null,
    planes: Planes = undefined,
    image: Handle = null,
    renderbuffer: u32 = 0,
    framebuffer: u32 = 0,
    /// What changed since it was drawn last.
    behind: Region = .{},
    /// All of it is old.
    stale: bool = true,
    /// Where a cursor is drawn into it.
    cursor: Rect = .{},

    fn current(c: *const Canvas) bool {
        return c.behind.empty() and !c.stale and c.cursor.empty();
    }
};

/// A picture of an app that the card still reads: the app gets it back after that.
const Leaving = struct { buffer: *objects.Buffer, fence: sys.fd_t };

pub const Cursor = struct { image: *const Image, version: u64, x: i32, y: i32 };

pub const Options = struct {
    /// The open card. -1: a pretend one, all in the processor. For the tests.
    fd: sys.fd_t,
    /// How the kernel calls its driver.
    driver: []const u8 = "",
};

pub const Card = struct {
    gpa: Allocator,
    f: gl_mod.Functions,
    gbm: gl_mod.Gbm,
    fd: sys.fd_t,
    /// We opened it, so we close it.
    owned: bool = false,
    device: Handle = null,
    display: Handle = null,
    context: Handle = null,
    /// Counts from 1; a new one after each crash of the card.
    generation: u32 = 0,
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,
    /// It isn't a real card: the driver draws with the processor, slower than we do.
    pretend: bool = false,
    /// The device's number, as apps are told. 0: unknown, so apps can't share pictures.
    number: u64 = 0,
    /// What apps may hand over.
    formats: std.ArrayList(Format) = .empty,
    /// Timelines work (sync.zig).
    timelines: bool = false,
    max_side: u32 = 0,

    /// The one for most pictures, and the one that also cuts and fades.
    plain: Program = .{},
    fine: Program = .{},
    /// For glass.
    kit: Kit = .{},
    /// The one in use.
    program: ?*const Program = null,
    /// What is drawn into: its size, and which pixel of the screen its first one is.
    target: struct { size: [2]f32 = .{ 1, 1 }, from: [2]f32 = .{ 0, 0 } } = .{},
    corners: u32 = 0,
    points: std.ArrayList([2]f32) = .empty,

    canvases: [2]Canvas = @splat(.{}),
    canvas_count: usize = 0,
    /// The one to draw into next.
    next: usize = 0,
    /// The one with the newest picture.
    newest: usize = 0,
    /// Drawn into the picture, or null: it has its own layer, or none is wanted.
    cursor: ?Cursor = null,
    /// The server keeps `cursor` up to date.
    draws_cursor: bool = false,
    cursor_texture: Texture = .{},
    cursor_version: ?u64 = null,

    /// How many shots there are.
    shots: usize = 0,
    /// The number of the last frame, and when the card is done with it.
    frame: u64 = 0,
    fence: ?sys.fd_t = null,
    leaving: std.ArrayList(Leaving) = .empty,
    /// The tests pretend that the card crashed.
    crash: bool = false,

    pub fn init(card: *Card, gpa: Allocator, o: Options) Error!void {
        if (std.mem.eql(u8, o.driver, "nvidia-drm")) gl_mod.onlyNvidia();
        card.* = .{ .gpa = gpa, .f = try .load(), .gbm = try .load(), .fd = o.fd };
        const f = &card.f;
        if (o.fd >= 0) {
            card.device = card.gbm.gbm_create_device(o.fd) orelse return error.NoDriver;
        }
        errdefer if (card.device) |d| card.gbm.gbm_device_destroy(d);
        card.display = f.eglGetPlatformDisplay(if (o.fd >= 0) egl.platform_gbm else egl.platform_surfaceless, card.device, null) orelse return error.NoDriver;
        if (f.eglInitialize(card.display, null, null) == 0) return error.NoDriver;
        errdefer _ = f.eglTerminate(card.display);
        const extras = f.eglQueryString(card.display, egl.extensions);
        for ([_][]const u8{ "EGL_KHR_no_config_context", "EGL_KHR_surfaceless_context", "EGL_EXT_image_dma_buf_import" }) |want| {
            if (!gl_mod.has(extras, want)) return error.NoDriver;
        }
        if (!gl_mod.has(extras, "EGL_ANDROID_native_fence_sync")) f.eglCreateSyncKHR = null;
        if (!gl_mod.has(extras, "EGL_EXT_image_dma_buf_import_modifiers")) f.eglQueryDmaBufFormatsEXT = null;
        errdefer card.freeLists();
        try card.start(extras);
        errdefer card.end();
        try card.readFormats();
        card.number = card.findNumber(o.fd);
        card.timelines = o.fd >= 0 and f.eglCreateSyncKHR != null and sync.works(o.fd);
    }

    /// Only for drawing: a screen belongs to the monitor's part, which has the card open already.
    pub fn open(card: *Card, gpa: Allocator, path: [*:0]const u8) (Error || error{NoFile})!void {
        const fd = sys.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch return error.NoFile;
        errdefer sys.close(fd);
        var driver: [32]u8 = undefined;
        var version: drm.Version = .{ .name = &driver, .name_len = driver.len };
        drm.call(fd, drm.request.version, &version) catch return error.NoDriver;
        try card.init(gpa, .{ .fd = fd, .driver = driver[0..@min(version.name_len, driver.len)] });
        card.owned = true;
    }

    /// With more than one of these in a program (the tests), the one to use must say so first.
    pub fn use(card: *Card) void {
        _ = card.f.eglMakeCurrent(card.display, null, null, card.context);
    }

    pub fn deinit(card: *Card) void {
        for (card.leaving.items) |l| {
            sys.close(l.fence);
            l.buffer.finished();
        }
        if (card.fence) |fd| sys.close(fd);
        card.drop(&card.cursor_texture);
        for (card.canvases[0..card.canvas_count]) |*c| card.freeCanvas(c);
        card.end();
        _ = card.f.eglTerminate(card.display);
        if (card.device) |d| card.gbm.gbm_device_destroy(d);
        card.freeLists();
        if (card.owned) sys.close(card.fd);
        card.* = undefined;
    }

    fn freeLists(card: *Card) void {
        card.formats.deinit(card.gpa);
        card.points.deinit(card.gpa);
        card.leaving.deinit(card.gpa);
    }

    pub fn name(card: *const Card) []const u8 {
        return card.name_buf[0..card.name_len];
    }

    // ── starting, and starting again ─────────────────────────────────────────────────────────

    /// Makes the context and all that is in it but canvases.
    fn start(card: *Card, extras: ?[*:0]const u8) Error!void {
        const f = &card.f;
        _ = f.eglBindAPI(egl.es_api);
        const Want = struct { attribute: [2]i32, extra: ?[]const u8 = null };
        // Less from the end if the driver refuses. NVIDIA's may empty our pictures while the PC
        // sleeps or shows another text screen; that is told like a crash.
        const wants = [_]Want{
            .{ .attribute = .{ egl.major, 3 } },
            .{ .attribute = .{ egl.reset_strategy, egl.lose_context }, .extra = "EGL_EXT_create_context_robustness" },
            .{ .attribute = .{ egl.purge_is_loss, 1 }, .extra = "EGL_NV_robustness_video_memory_purge" },
            // Our work goes before that of apps.
            .{ .attribute = .{ egl.priority, egl.priority_high }, .extra = "EGL_IMG_context_priority" },
        };
        var attributes: [2 * wants.len + 1]i32 = undefined;
        for (0..wants.len) |less| {
            var n: usize = 0;
            for (wants[0 .. wants.len - less]) |want| {
                if (want.extra) |extra| if (!gl_mod.has(extras, extra)) continue;
                attributes[n..][0..2].* = want.attribute;
                n += 2;
            }
            attributes[n] = egl.none;
            card.context = f.eglCreateContext(card.display, null, null, &attributes);
            if (card.context != null) break;
        } else return error.Refused;
        errdefer {
            _ = f.eglDestroyContext(card.display, card.context);
            card.context = null;
        }
        if (f.eglMakeCurrent(card.display, null, null, card.context) == 0) return error.Refused;
        errdefer _ = f.eglMakeCurrent(card.display, null, null, null);
        const has_all = for ([_][]const u8{ "GL_OES_EGL_image", "GL_EXT_texture_format_BGRA8888" }) |want| {
            if (!gl_mod.has(f.glGetString(gl.extensions), want)) break false;
        } else true;
        if (!has_all) return error.NoDriver;
        const text = std.mem.span(f.glGetString(gl.renderer) orelse "?");
        card.name_len = @min(text.len, card.name_buf.len);
        @memcpy(card.name_buf[0..card.name_len], text[0..card.name_len]);
        card.pretend = std.mem.find(u8, text, "llvmpipe") != null or std.mem.find(u8, text, "softpipe") != null;
        var side: i32 = 0;
        f.glGetIntegerv(gl.max_texture_size, &side);
        card.max_side = @intCast(@max(side, 0));

        card.plain = try card.build(plain_fragment);
        errdefer f.glDeleteProgram(card.plain.id);
        card.fine = try card.build(fine_fragment);
        errdefer f.glDeleteProgram(card.fine.id);
        try card.kit.start(card);
        card.program = null;
        f.glGenBuffers(1, &card.corners);
        f.glBindBuffer(gl.array_buffer, card.corners);
        f.glVertexAttribPointer(0, 2, gl.float, 0, 8, 0);
        f.glEnableVertexAttribArray(0);
        f.glBlendFunc(gl.one, gl.one_minus_src_alpha);
        f.glDisable(gl.dither);
        card.generation += 1;
        card.cursor_version = null;
    }

    fn end(card: *Card) void {
        const f = &card.f;
        card.kit.end(card);
        f.glDeleteBuffers(1, &card.corners);
        f.glDeleteProgram(card.plain.id);
        f.glDeleteProgram(card.fine.id);
        _ = f.eglMakeCurrent(card.display, null, null, null);
        _ = f.eglDestroyContext(card.display, card.context);
        card.context = null;
    }

    /// After a crash of the card: everything new. Pictures of apps come back when they are drawn.
    pub fn restart(card: *Card) Error!void {
        const f = &card.f;
        for (card.canvases[0..card.canvas_count]) |*c| card.unmount(c);
        card.end();
        if (card.fence) |fd| sys.close(fd);
        card.fence = null;
        try card.start(f.eglQueryString(card.display, egl.extensions));
        for (card.canvases[0..card.canvas_count]) |*c| {
            try card.mount(c);
            c.stale = true;
        }
    }

    const vertex =
        \\#version 300 es
        \\layout(location = 0) in vec2 corner;
        \\uniform vec4 to_clip;
        \\void main() {
        \\  gl_Position = vec4(corner * to_clip.xy + to_clip.zw, 0.0, 1.0);
        \\}
    ;
    // Each pixel finds its place in the picture by itself, so it doesn't matter which part of the
    // screen is drawn. `limits`: nothing outside the chosen part of a picture may bleed in.
    const head =
        \\#version 300 es
        \\precision highp float;
        \\uniform sampler2D picture;
        \\uniform vec2 from;
        \\uniform vec3 across;
        \\uniform vec3 down;
        \\uniform vec4 limits;
        \\out vec4 color;
        \\vec4 pixel(vec2 p) {
        \\  vec2 at = vec2(dot(across, vec3(p, 1.0)), dot(down, vec3(p, 1.0)));
        \\  return texture(picture, clamp(at, limits.xy, limits.zw));
        \\}
        \\
    ;
    const plain_fragment = head ++
        \\void main() {
        \\  color = pixel(gl_FragCoord.xy + from);
        \\}
    ;
    // `box` is the shape it is cut to; `shape` its radius, exponent, ring and how much shows. The
    // same sums as `paint.Clip`.
    const fine_fragment = head ++
        \\uniform vec4 box;
        \\uniform vec4 shape;
        \\float inside(vec2 p, float in_by) {
        \\  vec2 h = max((box.zw - box.xy) * 0.5 - in_by, 0.0);
        \\  float r = min(max(shape.x - in_by, 0.0), min(h.x, h.y));
        \\  vec2 q = abs(p - (box.xy + box.zw) * 0.5) - (h - r);
        \\  float d = max(q.x, q.y) - r;
        \\  if (q.x > 0.0 && q.y > 0.0 && r > 0.0) {
        \\    vec2 m = q / r;
        \\    vec2 a = pow(m, vec2(shape.y));
        \\    float s = a.x + a.y;
        \\    float n = pow(s, 1.0 / shape.y);
        \\    d = r * (n - 1.0) / (length(a / m) * n / s);
        \\  }
        \\  return clamp(0.5 - d, 0.0, 1.0);
        \\}
        \\void main() {
        \\  vec2 p = gl_FragCoord.xy + from;
        \\  float much = shape.w * inside(p, 0.0);
        \\  if (shape.z > 0.0) much *= 1.0 - inside(p, shape.z);
        \\  color = pixel(p) * much;
        \\}
    ;

    fn build(card: *Card, fragment: [*:0]const u8) Error!Program {
        var p: Program = .{ .id = try card.link(fragment) };
        inline for (.{ "to_clip", "from", "across", "down", "limits", "box", "shape" }) |name_of| {
            @field(p, name_of) = card.f.glGetUniformLocation(p.id, name_of);
        }
        return p;
    }

    /// A program of the card that finds each pixel's colour in this way.
    pub fn link(card: *Card, fragment: [*:0]const u8) Error!u32 {
        const f = &card.f;
        const id = f.glCreateProgram();
        errdefer f.glDeleteProgram(id);
        for ([_]u32{ gl.vertex_shader, gl.fragment_shader }, [_][*:0]const u8{ vertex, fragment }) |kind, source| {
            const shader = f.glCreateShader(kind);
            defer f.glDeleteShader(shader);
            f.glShaderSource(shader, 1, &.{source}, null);
            f.glCompileShader(shader);
            var ok: i32 = 0;
            f.glGetShaderiv(shader, gl.compile_status, &ok);
            if (ok == 0) return error.Refused;
            f.glAttachShader(id, shader);
        }
        f.glLinkProgram(id);
        var ok: i32 = 0;
        f.glGetProgramiv(id, gl.link_status, &ok);
        if (ok == 0) return error.Refused;
        return id;
    }

    /// Says what is drawn into from now on: a framebuffer of this size, whose first pixel is this
    /// one of the screen.
    pub fn aim(card: *Card, framebuffer: u32, width: u32, height: u32, x: i32, y: i32) void {
        const f = &card.f;
        f.glBindFramebuffer(gl.framebuffer, framebuffer);
        f.glViewport(0, 0, @intCast(width), @intCast(height));
        card.target = .{ .size = .{ @floatFromInt(width), @floatFromInt(height) }, .from = .{ @floatFromInt(x), @floatFromInt(y) } };
        card.program = null;
    }

    fn run(card: *Card, program: *const Program) void {
        if (card.program == program) return;
        const f = &card.f;
        const g = &card.target;
        card.program = program;
        f.glUseProgram(program.id);
        f.glUniform4f(program.to_clip, 2 / g.size[0], 2 / g.size[1], -1 - 2 * g.from[0] / g.size[0], -1 - 2 * g.from[1] / g.size[1]);
        f.glUniform2f(program.from, g.from[0], g.from[1]);
    }

    /// What the driver can draw with, of the kinds we know.
    fn readFormats(card: *Card) Error!void {
        const f = &card.f;
        const ask_formats = f.eglQueryDmaBufFormatsEXT orelse return;
        const ask_modifiers = f.eglQueryDmaBufModifiersEXT orelse return;
        var all: [512]u32 = undefined;
        var n: i32 = 0;
        if (ask_formats(card.display, all.len, &all, &n) == 0) return;
        for (known) |k| {
            if (std.mem.findScalar(u32, all[0..@intCast(std.math.clamp(n, 0, all.len))], k.fourcc) == null) continue;
            var modifiers: [256]u64 = undefined;
            var external: [256]u32 = undefined;
            var m: i32 = 0;
            if (ask_modifiers(card.display, k.fourcc, modifiers.len, &modifiers, &external, &m) == 0) continue;
            const count: usize = @intCast(std.math.clamp(m, 0, modifiers.len));
            for (modifiers[0..count], external[0..count]) |modifier, only_external| {
                if (only_external == 0) try card.formats.append(card.gpa, .{ .fourcc = k.fourcc, .modifier = modifier });
            }
        }
    }

    pub fn takes(card: *const Card, fourcc: u32, modifier: u64) bool {
        for (card.formats.items) |x| if (x.fourcc == fourcc and (x.modifier == modifier or modifier == unknown_modifier)) return true;
        return false;
    }

    /// The number of the card's file for drawing (renderD…), which any app may open.
    fn findNumber(card: *Card, fd: sys.fd_t) u64 {
        const f = &card.f;
        if (fd < 0) return 0;
        const attrib = f.eglQueryDisplayAttribEXT orelse return numberOf(fd);
        const string = f.eglQueryDeviceStringEXT orelse return numberOf(fd);
        var device: isize = 0;
        if (attrib(card.display, egl.device, &device) == 0 or device == 0) return numberOf(fd);
        const it: Handle = @ptrFromInt(@as(usize, @bitCast(device)));
        const extras = string(it, egl.extensions);
        const path = (if (gl_mod.has(extras, "EGL_EXT_device_drm_render_node")) string(it, egl.render_node) else null) orelse return numberOf(fd);
        const node = sys.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch return numberOf(fd);
        defer sys.close(node);
        return numberOf(node);
    }

    // ── canvases ─────────────────────────────────────────────────────────────────────────────

    /// Makes one or two canvases. `modifiers`: what the screen can show, or null for canvases that
    /// only we look at.
    pub fn makeCanvases(card: *Card, count: usize, width: u32, height: u32, modifiers: ?[]const u64) Error!void {
        std.debug.assert(card.canvas_count == 0 and count <= card.canvases.len);
        if (@max(width, height) > card.max_side) return error.Refused;
        errdefer card.dropCanvases();
        while (card.canvas_count < count) {
            const c = &card.canvases[card.canvas_count];
            c.* = .{};
            c.planes = .{ .width = width, .height = height, .fourcc = drm.format.xrgb8888, .modifier = unknown_modifier };
            if (card.device) |device| try card.allocate(c, device, modifiers);
            card.mount(c) catch |err| {
                card.freeCanvas(c);
                return err;
            };
            card.canvas_count += 1;
        }
        card.next = 0;
        card.newest = 0;
    }

    /// Waits until all that was asked of it is drawn.
    pub fn quiet(card: *Card) void {
        card.f.glFinish();
    }

    pub fn dropCanvases(card: *Card) void {
        for (card.canvases[0..card.canvas_count]) |*c| card.freeCanvas(c);
        card.canvas_count = 0;
    }

    fn allocate(card: *Card, c: *Canvas, device: Handle, modifiers: ?[]const u64) Error!void {
        const g = &card.gbm;
        var both: std.ArrayList(u64) = .empty;
        defer both.deinit(card.gpa);
        for (card.formats.items) |x| {
            if (x.fourcc != c.planes.fourcc) continue;
            if (modifiers) |list| if (std.mem.findScalar(u64, list, x.modifier) == null) continue;
            try both.append(card.gpa, x.modifier);
        }
        const uses: u32 = gl_mod.gbm.rendering | if (modifiers != null) @as(u32, gl_mod.gbm.scanout) else 0;
        const w = c.planes.width;
        const h = c.planes.height;
        if (both.items.len > 0) c.bo = g.gbm_bo_create_with_modifiers2(device, w, h, c.planes.fourcc, both.items.ptr, @intCast(both.items.len), uses);
        // A driver that knows no modifiers.
        if (c.bo == null) c.bo = g.gbm_bo_create(device, w, h, c.planes.fourcc, uses);
        const bo = c.bo orelse return error.Refused;
        errdefer {
            c.planes.close();
            g.gbm_bo_destroy(bo);
            c.bo = null;
        }
        c.planes.modifier = g.gbm_bo_get_modifier(bo);
        const n = g.gbm_bo_get_plane_count(bo);
        if (n < 1 or n > 4) return error.Refused;
        c.planes.count = @intCast(n);
        for (0..c.planes.count) |i| {
            c.planes.fds[i] = g.gbm_bo_get_fd_for_plane(bo, @intCast(i));
            if (c.planes.fds[i] < 0) return error.Refused;
            c.planes.offsets[i] = g.gbm_bo_get_offset(bo, @intCast(i));
            c.planes.strides[i] = g.gbm_bo_get_stride_for_plane(bo, @intCast(i));
        }
    }

    /// Prepares a canvas for drawing in this context.
    fn mount(card: *Card, c: *Canvas) Error!void {
        const f = &card.f;
        errdefer card.unmount(c);
        f.glGenRenderbuffers(1, &c.renderbuffer);
        f.glBindRenderbuffer(gl.renderbuffer, c.renderbuffer);
        if (c.bo != null) {
            c.image = try card.imageOf(&c.planes);
            f.glEGLImageTargetRenderbufferStorageOES(gl.renderbuffer, c.image);
        } else f.glRenderbufferStorage(gl.renderbuffer, gl.rgba8, @intCast(c.planes.width), @intCast(c.planes.height));
        f.glGenFramebuffers(1, &c.framebuffer);
        f.glBindFramebuffer(gl.framebuffer, c.framebuffer);
        f.glFramebufferRenderbuffer(gl.framebuffer, gl.color_attachment, gl.renderbuffer, c.renderbuffer);
        const good = f.glCheckFramebufferStatus(gl.framebuffer) == gl.framebuffer_complete;
        if (f.glGetError() != 0 or !good) return error.Refused;
    }

    fn unmount(card: *Card, c: *Canvas) void {
        const f = &card.f;
        f.glDeleteFramebuffers(1, &c.framebuffer);
        f.glDeleteRenderbuffers(1, &c.renderbuffer);
        if (c.image) |image| _ = f.eglDestroyImageKHR(card.display, image);
        c.framebuffer = 0;
        c.renderbuffer = 0;
        c.image = null;
    }

    fn freeCanvas(card: *Card, c: *Canvas) void {
        card.unmount(c);
        if (c.bo) |bo| {
            c.planes.close();
            card.gbm.gbm_bo_destroy(bo);
        }
        c.behind.deinit(card.gpa);
        c.* = .{};
    }

    /// The card's name for a plane's memory, for the kernel.
    pub fn kernelHandle(card: *const Card, c: *const Canvas, plane: usize) u32 {
        return @truncate(card.gbm.gbm_bo_get_handle_for_plane(c.bo, @intCast(plane)));
    }

    // ── pictures ─────────────────────────────────────────────────────────────────────────────

    fn imageOf(card: *Card, b: *const Planes) Error!Handle {
        var list: [7 + 10 * 4]i32 = undefined;
        list[0..6].* = .{ egl.width, @intCast(b.width), egl.height, @intCast(b.height), egl.fourcc, @bitCast(b.fourcc) };
        var n: usize = 6;
        for (0..b.count) |i| {
            list[n..][0..6].* = .{ egl.plane[i], b.fds[i], egl.plane[i] + 1, @bitCast(b.offsets[i]), egl.plane[i] + 2, @bitCast(b.strides[i]) };
            n += 6;
            if (b.modifier == unknown_modifier) continue;
            list[n..][0..4].* = .{ egl.plane_modifier[i], @bitCast(@as(u32, @truncate(b.modifier))), egl.plane_modifier[i] + 1, @bitCast(@as(u32, @truncate(b.modifier >> 32))) };
            n += 4;
        }
        list[n] = egl.none;
        return card.f.eglCreateImageKHR(card.display, null, egl.linux_dma_buf, null, &list) orelse error.Refused;
    }

    /// Makes the card's picture of an app's buffer usable, or freshens it: the app drew in it since.
    pub fn take(card: *Card, t: *Texture, b: *const Planes) Error!void {
        const f = &card.f;
        if (t.generation != card.generation) {
            const image = try card.imageOf(b);
            t.* = .{ .image = image };
            f.glGenTextures(1, &t.id);
            t.generation = card.generation;
            f.glBindTexture(gl.texture_2d, t.id);
            card.dress();
        } else f.glBindTexture(gl.texture_2d, t.id);
        f.glEGLImageTargetTexture2DOES(gl.texture_2d, t.image);
        if (f.glGetError() != 0) {
            card.drop(t);
            return error.Refused;
        }
    }

    /// Sends the changed parts of a picture in memory to the card. Of a `solid` one the card leaves out the
    /// fourth byte.
    pub fn upload(card: *Card, t: *Texture, width: u32, height: u32, pixels: []const u32, solid: bool, unsent: *Region) Error!void {
        const f = &card.f;
        const all: Rect = .of(0, 0, @intCast(width), @intCast(height));
        const new = t.generation != card.generation;
        if (new) {
            if (@max(width, height) > card.max_side) return error.Refused;
            t.* = .{ .generation = card.generation };
            f.glGenTextures(1, &t.id);
        } else if (unsent.empty()) return;
        f.glBindTexture(gl.texture_2d, t.id);
        if (new) {
            card.dress();
            f.glTexStorage2D(gl.texture_2d, 1, gl.bgra8, @intCast(width), @intCast(height));
            if (solid) f.glTexParameteri(gl.texture_2d, gl.texture_swizzle_a, gl.one);
        }
        f.glPixelStorei(gl.unpack_row_length, @intCast(width));
        for (if (new) &[_]Rect{all} else unsent.rects()) |r| {
            const first = @as(usize, @intCast(r.y0)) * width + @as(usize, @intCast(r.x0));
            f.glTexSubImage2D(gl.texture_2d, 0, r.x0, r.y0, r.width(), r.height(), gl.bgra, gl.unsigned_byte, pixels[first..].ptr);
        }
        f.glPixelStorei(gl.unpack_row_length, 0);
        unsent.clear();
        if (f.glGetError() != 0) {
            card.drop(t);
            return error.OutOfMemory;
        }
    }

    /// What every new texture needs.
    fn dress(card: *Card) void {
        const f = &card.f;
        for ([_]u32{ gl.min_filter, gl.mag_filter }) |k| f.glTexParameteri(gl.texture_2d, k, gl.nearest);
        for ([_]u32{ gl.wrap_s, gl.wrap_t }) |k| f.glTexParameteri(gl.texture_2d, k, gl.clamp_to_edge);
    }

    pub fn drop(card: *Card, t: *Texture) void {
        // After a crash its number may mean something else.
        if (t.generation == card.generation) card.f.glDeleteTextures(1, &t.id);
        // Images belong to the display, not to the context.
        if (t.image) |image| _ = card.f.eglDestroyImageKHR(card.display, image);
        t.* = .{};
    }

    /// The pixels of an app's picture that is in the card. Slow: for cursors.
    pub fn readBack(card: *Card, gpa: Allocator, t: *Texture, b: *const Planes) Error![]u32 {
        const f = &card.f;
        try card.take(t, b);
        const pixels = try gpa.alloc(u32, @as(usize, b.width) * b.height);
        errdefer gpa.free(pixels);
        var framebuffer: u32 = 0;
        f.glGenFramebuffers(1, &framebuffer);
        defer f.glDeleteFramebuffers(1, &framebuffer);
        f.glBindFramebuffer(gl.framebuffer, framebuffer);
        f.glFramebufferTexture2D(gl.framebuffer, gl.color_attachment, gl.texture_2d, t.id, 0);
        if (f.glCheckFramebufferStatus(gl.framebuffer) != gl.framebuffer_complete) return error.Refused;
        try card.readPixels(b.width, b.height, pixels);
        return pixels;
    }

    /// What the newest canvas shows. The caller frees it.
    pub fn read(card: *Card, gpa: Allocator) Error![]u32 {
        const c = &card.canvases[card.newest];
        const pixels = try gpa.alloc(u32, @as(usize, c.planes.width) * c.planes.height);
        errdefer gpa.free(pixels);
        card.f.glBindFramebuffer(gl.framebuffer, c.framebuffer);
        try card.readPixels(c.planes.width, c.planes.height, pixels);
        for (pixels) |*pixel| pixel.* |= 0xff000000;
        return pixels;
    }

    /// The pixels of a shot, as many as it has.
    pub fn readShot(card: *Card, s: *const Shot, into: []u32) Error!void {
        if (!s.usable()) return error.Lost;
        std.debug.assert(into.len == @as(usize, s.width) * s.height);
        card.f.glBindFramebuffer(gl.framebuffer, s.framebuffer);
        try card.readPixels(s.width, s.height, into);
    }

    fn readPixels(card: *Card, width: u32, height: u32, into: []u32) Error!void {
        const f = &card.f;
        f.glReadPixels(0, 0, @intCast(width), @intCast(height), gl.rgba, gl.unsigned_byte, into.ptr);
        if (f.glGetError() != 0) return error.Refused;
        // The other way around: red comes first here.
        for (into) |*pixel| pixel.* = pixel.* & 0xff00ff00 | (pixel.* >> 16 & 0xff) | (pixel.* & 0xff) << 16;
    }

    // ── a frame ──────────────────────────────────────────────────────────────────────────────

    /// Notes what changed on the screen, for every canvas.
    pub fn note(card: *Card, damage: *const Region) void {
        for (card.canvases[0..card.canvas_count]) |*c| {
            for (damage.rects()) |r| c.behind.add(card.gpa, r) catch {
                c.stale = true;
            };
            c.behind.roughen(64);
        }
    }

    /// Everything must be drawn again.
    pub fn spoil(card: *Card) void {
        for (card.canvases[0..card.canvas_count]) |*c| c.stale = true;
    }

    /// Draws the painter's list into the next canvas, or finds that the newest one is still right.
    /// `Lost`: the card crashed; call `restart`.
    pub fn draw(card: *Card, painter: *paint.Painter) Error!void {
        const f = &card.f;
        if (card.crash) {
            card.crash = false;
            return error.Lost;
        }
        if (card.cursor == null and card.canvases[card.newest].current()) return;
        const c = &card.canvases[card.next];
        const bounds = painter.bounds();
        if (!c.cursor.empty()) try c.behind.add(card.gpa, c.cursor);
        if (c.stale) {
            c.behind.clear();
            try c.behind.add(card.gpa, bounds);
        }
        try painter.plan(&c.behind);
        card.points.clearRetainingCapacity();
        try card.points.ensureTotalCapacity(card.gpa, 6 * (painter.pieces.items.len + 1));

        f.glDisable(gl.blend);
        card.aim(c.framebuffer, painter.width, painter.height, 0, 0);
        if (!painter.left.empty()) {
            f.glEnable(gl.scissor_test);
            f.glClearColor(channel(painter.background, 16), channel(painter.background, 8), channel(painter.background, 0), 1);
            for (painter.left.rects()) |r| {
                f.glScissor(r.x0, r.y0, r.width(), r.height());
                f.glClear(gl.color_buffer);
            }
            f.glDisable(gl.scissor_test);
        }
        // All corners first, then one call for each run of pieces that belong together.
        const pieces = painter.pieces.items;
        const items = painter.list.items.items;
        var i = pieces.len;
        while (i > 0) {
            i -= 1;
            card.quad(pieces[i].rect);
        }
        if (card.cursor) |cursor| card.cursorCorners(c, cursor, bounds) else c.cursor = .{};
        f.glBufferData(gl.array_buffer, @intCast(card.points.items.len * 8), card.points.items.ptr, gl.stream_draw);
        var at: i32 = 0;
        i = pieces.len;
        while (i > 0) {
            const piece = pieces[i - 1];
            var n: i32 = 0;
            while (i > 0 and pieces[i - 1].element == piece.element and pieces[i - 1].solid == piece.solid and pieces[i - 1].cut == piece.cut) : (i -= 1) n += 6;
            const e = &items[piece.element];
            defer at += n;
            // One bad picture leaves a hole, not a dead screen.
            if (!card.wear(e, piece.solid, piece.cut)) continue;
            f.glDrawArrays(gl.triangles, at, n);
        }
        if (!c.cursor.empty()) if (card.pickCursor(card.cursor.?)) {
            f.glEnable(gl.blend);
            const cursor = card.cursor.?;
            const w: f32 = @floatFromInt(cursor.image.width);
            const h: f32 = @floatFromInt(cursor.image.height);
            card.run(&card.plain);
            f.glUniform3f(card.plain.across, 1 / w, 0, @as(f32, @floatFromInt(cursor.image.tip[0] - cursor.x)) / w);
            f.glUniform3f(card.plain.down, 0, 1 / h, @as(f32, @floatFromInt(cursor.image.tip[1] - cursor.y)) / h);
            f.glUniform4f(card.plain.limits, 0, 0, 1, 1);
            f.glDrawArrays(gl.triangles, at, 6);
        };
        card.finish();
        if (f.glGetGraphicsResetStatusEXT) |status| if (status() != 0) return error.Lost;
        // Apps' broken pictures may have left errors. They are not ours.
        _ = f.glGetError();
        c.behind.clear();
        c.stale = false;
        card.newest = card.next;
        card.next = (card.next + 1) % card.canvas_count;
        card.kit.sweep(card, false);
    }

    /// Hands the frame to the card and gets its fence.
    fn finish(card: *Card) void {
        const f = &card.f;
        card.frame += 1;
        if (card.fence) |fd| sys.close(fd);
        card.fence = null;
        if (f.eglCreateSyncKHR) |create| if (create(card.display, egl.native_fence, null)) |s| {
            // Its file exists only after a flush.
            f.glFlush();
            const fd = if (f.eglDupNativeFenceFDANDROID) |dup| dup(card.display, s) else -1;
            if (f.eglDestroySyncKHR) |destroy| _ = destroy(card.display, s);
            if (fd >= 0) card.fence = fd;
        };
        if (card.fence == null) f.glFinish();
    }

    fn channel(color: u32, shift: u5) f32 {
        return @as(f32, @floatFromInt(color >> shift & 0xff)) / 255;
    }

    /// Two triangles: a part of the screen.
    fn quad(card: *Card, r: Rect) void {
        const x = [2]f32{ @floatFromInt(r.x0), @floatFromInt(r.x1) };
        const y = [2]f32{ @floatFromInt(r.y0), @floatFromInt(r.y1) };
        for ([_]usize{ 0, 1, 2, 2, 1, 3 }) |i| card.points.appendAssumeCapacity(.{ x[i & 1], y[i >> 1] });
    }

    /// Prepares everything to draw parts of this picture. False: it can't be used.
    fn wear(card: *Card, e: *const paint.Element, solid: bool, cut: bool) bool {
        const f = &card.f;
        const t, const filter: Filter = switch (e.from) {
            .picture => |pic| .{ pic.ready(card) catch return false, if (e.exact or e.crisp) .sharp else .smooth },
            .shot => |s| if (s.usable()) .{ &s.texture, if (s.small) .small else if (e.crisp) .sharp else .smooth } else return false,
        };
        f.glBindTexture(gl.texture_2d, t.id);
        if (t.filter != filter) {
            t.filter = filter;
            f.glTexParameteri(gl.texture_2d, gl.min_filter, switch (filter) {
                .sharp => gl.nearest,
                .smooth => gl.linear,
                .small => gl.linear_mipmap_linear,
            });
            f.glTexParameteri(gl.texture_2d, gl.mag_filter, if (filter == .sharp) gl.nearest else gl.linear);
        }
        if (e.from == .picture) e.from.picture.frame = card.frame + 1;

        const plain = solid or e.plain() or e.bare(cut);
        const program: *const Program = if (plain) &card.plain else &card.fine;
        card.run(program);
        if (solid) f.glDisable(gl.blend) else f.glEnable(gl.blend);
        const map: paint.Map = .init(e);
        const w: f64 = @floatFromInt(e.look.picture[0]);
        const h: f64 = @floatFromInt(e.look.picture[1]);
        f.glUniform3f(program.across, @floatCast(map.xx / w), @floatCast(map.xy / w), @floatCast(map.x0 / w));
        f.glUniform3f(program.down, @floatCast(map.yx / h), @floatCast(map.yy / h), @floatCast(map.y0 / h));
        if (e.exact) f.glUniform4f(program.limits, 0, 0, 1, 1) else f.glUniform4f(program.limits, @floatCast((map.low[0] + 0.5) / w), @floatCast((map.low[1] + 0.5) / h), @floatCast((map.high[0] + 0.5) / w), @floatCast((map.high[1] + 0.5) / h));
        if (plain) return true;
        const r = e.look.rect;
        // Without a shape: one that ends outside of all it may change.
        const c: paint.Clip = e.look.clip orelse .of(.{ .x0 = r.x0 -| 9, .y0 = r.y0 -| 9, .x1 = r.x1 +| 9, .y1 = r.y1 +| 9 }, 0, 2);
        f.glUniform4f(program.box, c.x0, c.y0, c.x1, c.y1);
        f.glUniform4f(program.shape, c.radius, c.exponent, c.ring, e.look.opacity);
        return true;
    }

    // ── whole windows as one picture ─────────────────────────────────────────────────────────

    /// An empty one. `small`: it will be drawn smaller.
    pub fn makeShot(card: *Card, width: u32, height: u32, small: bool) Error!Shot {
        const f = &card.f;
        if (width == 0 or height == 0 or @max(width, height) > card.max_side) return error.Refused;
        var s: Shot = .{ .card = card, .width = width, .height = height, .small = small };
        s.texture.generation = card.generation;
        f.glGenTextures(1, &s.texture.id);
        errdefer card.drop(&s.texture);
        f.glBindTexture(gl.texture_2d, s.texture.id);
        card.dress();
        f.glTexStorage2D(gl.texture_2d, if (small) std.math.log2_int(u32, @max(width, height)) + 1 else 1, gl.rgba8, @intCast(width), @intCast(height));
        f.glGenFramebuffers(1, &s.framebuffer);
        errdefer f.glDeleteFramebuffers(1, &s.framebuffer);
        f.glBindFramebuffer(gl.framebuffer, s.framebuffer);
        f.glFramebufferTexture2D(gl.framebuffer, gl.color_attachment, gl.texture_2d, s.texture.id, 0);
        const good = f.glCheckFramebufferStatus(gl.framebuffer) == gl.framebuffer_complete;
        if (f.glGetError() != 0 or !good) return error.Refused;
        card.shots += 1;
        return s;
    }

    /// Draws a list into it, the lowest first, as it lies in `area` of the screen. `alone`: no frame
    /// follows at once, so the apps' pictures are watched from here.
    pub fn shoot(card: *Card, s: *Shot, list: *const paint.List, area: Rect, alone: bool) Error!void {
        return card.shootOn(s, list, area, alone, 0);
    }

    /// The same on a colour.
    pub fn shootOn(card: *Card, s: *Shot, list: *const paint.List, area: Rect, alone: bool, on: u32) Error!void {
        const f = &card.f;
        if (!s.usable()) return error.Lost;
        s.area = area;
        try card.drawAll(s.framebuffer, s.width, s.height, list, area, on);
        if (s.small) {
            f.glBindTexture(gl.texture_2d, s.texture.id);
            f.glGenerateMipmap(gl.texture_2d);
        }
        if (alone) card.finish();
        _ = f.glGetError();
    }

    /// Draws all that is in `area` into a framebuffer, on this colour.
    pub fn drawAll(card: *Card, framebuffer: u32, width: u32, height: u32, list: *const paint.List, area: Rect, on: u32) Error!void {
        const f = &card.f;
        card.aim(framebuffer, width, height, area.x0, area.y0);
        f.glClearColor(channel(on, 16), channel(on, 8), channel(on, 0), channel(on, 24));
        f.glClear(gl.color_buffer);
        const items = list.items.items;
        card.points.clearRetainingCapacity();
        try card.points.ensureTotalCapacity(card.gpa, 6 * items.len);
        for (items) |*e| card.quad(e.look.rect);
        f.glBufferData(gl.array_buffer, @intCast(card.points.items.len * 8), card.points.items.ptr, gl.stream_draw);
        const seen: Rect = .of(area.x0, area.y0, @intCast(width), @intCast(height));
        for (items, 0..) |*e, i| {
            if (e.look.rect.intersect(seen).empty()) continue;
            if (card.wear(e, e.look.solid and e.plain(), true)) f.glDrawArrays(gl.triangles, @intCast(6 * i), 6);
        }
    }

    fn cursorCorners(card: *Card, c: *Canvas, cursor: Cursor, bounds: Rect) void {
        const image = cursor.image;
        const all: Rect = .of(cursor.x - image.tip[0], cursor.y - image.tip[1], @intCast(image.width), @intCast(image.height));
        c.cursor = all.intersect(bounds);
        if (c.cursor.empty()) return;
        card.quad(all);
    }

    fn pickCursor(card: *Card, cursor: Cursor) bool {
        const image = cursor.image;
        if (card.cursor_version != cursor.version) {
            card.drop(&card.cursor_texture);
            var all: Region = .{};
            card.upload(&card.cursor_texture, image.width, image.height, image.pixels, false, &all) catch return false;
            card.cursor_version = cursor.version;
        }
        card.f.glBindTexture(gl.texture_2d, card.cursor_texture.id);
        return true;
    }

    // ── giving pictures back ─────────────────────────────────────────────────────────────────

    /// What to wait for before something last used in `frame` may change. Null: nothing. The last
    /// frame's fence stands for all before it.
    pub fn busyWith(card: *const Card, frame: u64) ?sys.fd_t {
        const fd = card.fence orelse return null;
        return if (frame > 0 and !sync.done(fd)) fd else null;
    }

    /// An app's picture isn't shown any more. The app hears of it once the card has read it.
    pub fn giveBack(card: *Card, buffer: *objects.Buffer, frame: u64) void {
        const fence = card.busyWith(frame) orelse return buffer.finished();
        const own = sync.dup(fence) orelse {
            sync.wait(fence, std.time.ns_per_s);
            return buffer.finished();
        };
        card.leaving.append(card.gpa, .{ .buffer = buffer, .fence = own }) catch {
            sync.wait(own, std.time.ns_per_s);
            sys.close(own);
            buffer.finished();
        };
    }

    /// Tells apps about pictures the card is done with. Call it each turn.
    pub fn settle(card: *Card) void {
        var i: usize = 0;
        while (i < card.leaving.items.len) {
            const l = card.leaving.items[i];
            if (!sync.done(l.fence)) {
                i += 1;
                continue;
            }
            sys.close(l.fence);
            _ = card.leaving.orderedRemove(i);
            l.buffer.finished();
        }
    }
};

/// The kernel's number of an open device.
pub fn numberOf(fd: sys.fd_t) u64 {
    const linux = std.os.linux;
    var st = std.mem.zeroes(linux.Statx);
    _ = sys.check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .TYPE = true }, &st)) catch return 0;
    const major: u64 = st.rdev_major;
    const minor: u64 = st.rdev_minor;
    return (major & 0xfffff000) << 32 | (major & 0xfff) << 8 | (minor & 0xffffff00) << 12 | (minor & 0xff);
}
