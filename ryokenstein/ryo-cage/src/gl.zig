//! The graphics driver's doors: EGL, OpenGL ES and GBM, found when the program starts. Without them
//! it still runs, and the processor draws. scripts/check-headers.sh compares the numbers with the
//! drivers' own headers.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;

pub const Handle = ?*anyopaque;

pub const egl = struct {
    pub const platform_gbm = 0x31d7;
    pub const platform_surfaceless = 0x31dd;
    pub const none = 0x3038;
    pub const extensions = 0x3055;
    pub const es_api = 0x30a0;
    pub const major = 0x3098;
    pub const reset_strategy = 0x31bd;
    pub const lose_context = 0x31bf;
    pub const purge_is_loss = 0x334c;
    pub const priority = 0x3100;
    pub const priority_high = 0x3101;
    pub const height = 0x3056;
    pub const width = 0x3057;
    pub const linux_dma_buf = 0x3270;
    pub const fourcc = 0x3271;
    /// For each plane: the file, where it begins, a row's length; and the two halves of the modifier.
    pub const plane = [4]i32{ 0x3272, 0x3275, 0x3278, 0x3440 };
    pub const plane_modifier = [4]i32{ 0x3443, 0x3445, 0x3447, 0x3449 };
    pub const native_fence = 0x3144;
    pub const device = 0x322c;
    pub const render_node = 0x3377;
};

pub const gl = struct {
    pub const texture_2d = 0x0de1;
    pub const texture0 = 0x84c0;
    pub const framebuffer = 0x8d40;
    pub const read_framebuffer = 0x8ca8;
    pub const draw_framebuffer = 0x8ca9;
    pub const renderbuffer = 0x8d41;
    pub const color_attachment = 0x8ce0;
    pub const framebuffer_complete = 0x8cd5;
    pub const rgba8 = 0x8058;
    pub const rgb10_a2 = 0x8059;
    pub const bgra8 = 0x93a1;
    pub const bgra = 0x80e1;
    pub const rgba = 0x1908;
    pub const unsigned_byte = 0x1401;
    pub const float = 0x1406;
    pub const min_filter = 0x2801;
    pub const mag_filter = 0x2800;
    pub const wrap_s = 0x2802;
    pub const wrap_t = 0x2803;
    pub const nearest = 0x2600;
    pub const linear = 0x2601;
    pub const linear_mipmap_nearest = 0x2701;
    pub const linear_mipmap_linear = 0x2703;
    pub const clamp_to_edge = 0x812f;
    pub const texture_swizzle_a = 0x8e45;
    pub const unpack_row_length = 0x0cf2;
    pub const blend = 0x0be2;
    pub const scissor_test = 0x0c11;
    pub const dither = 0x0bd0;
    pub const one = 1;
    pub const one_minus_src_alpha = 0x0303;
    pub const color_buffer = 0x4000;
    pub const triangles = 4;
    pub const array_buffer = 0x8892;
    pub const stream_draw = 0x88e0;
    pub const vertex_shader = 0x8b31;
    pub const fragment_shader = 0x8b30;
    pub const compile_status = 0x8b81;
    pub const link_status = 0x8b82;
    pub const renderer = 0x1f01;
    pub const extensions = 0x1f03;
    pub const max_texture_size = 0x0d33;
};

pub const gbm = struct {
    pub const scanout = 1;
    pub const rendering = 4;
};

const Name = [*:0]const u8;

/// Every function we use. A field's name is the function's name.
pub const Functions = struct {
    // EGL. The first is found in the library, the others through it.
    eglGetProcAddress: *const fn (Name) callconv(.c) Handle,
    eglGetPlatformDisplay: *const fn (u32, Handle, ?[*]const isize) callconv(.c) Handle,
    eglInitialize: *const fn (Handle, ?*i32, ?*i32) callconv(.c) u32,
    eglTerminate: *const fn (Handle) callconv(.c) u32,
    eglQueryString: *const fn (Handle, i32) callconv(.c) ?Name,
    eglBindAPI: *const fn (u32) callconv(.c) u32,
    eglCreateContext: *const fn (Handle, Handle, Handle, [*]const i32) callconv(.c) Handle,
    eglDestroyContext: *const fn (Handle, Handle) callconv(.c) u32,
    eglMakeCurrent: *const fn (Handle, Handle, Handle, Handle) callconv(.c) u32,
    eglCreateImageKHR: *const fn (Handle, Handle, u32, Handle, [*]const i32) callconv(.c) Handle,
    eglDestroyImageKHR: *const fn (Handle, Handle) callconv(.c) u32,
    // GLES.
    glEGLImageTargetTexture2DOES: *const fn (u32, Handle) callconv(.c) void,
    glEGLImageTargetRenderbufferStorageOES: *const fn (u32, Handle) callconv(.c) void,
    glGetString: *const fn (u32) callconv(.c) ?Name,
    glGetIntegerv: *const fn (u32, *i32) callconv(.c) void,
    glGetError: *const fn () callconv(.c) u32,
    glGenTextures: *const fn (i32, *u32) callconv(.c) void,
    glDeleteTextures: *const fn (i32, *const u32) callconv(.c) void,
    glBindTexture: *const fn (u32, u32) callconv(.c) void,
    glActiveTexture: *const fn (u32) callconv(.c) void,
    glTexParameteri: *const fn (u32, u32, i32) callconv(.c) void,
    glTexStorage2D: *const fn (u32, i32, u32, i32, i32) callconv(.c) void,
    glTexSubImage2D: *const fn (u32, i32, i32, i32, i32, i32, u32, u32, ?*const anyopaque) callconv(.c) void,
    glGenerateMipmap: *const fn (u32) callconv(.c) void,
    glPixelStorei: *const fn (u32, i32) callconv(.c) void,
    glGenFramebuffers: *const fn (i32, *u32) callconv(.c) void,
    glDeleteFramebuffers: *const fn (i32, *const u32) callconv(.c) void,
    glBindFramebuffer: *const fn (u32, u32) callconv(.c) void,
    glFramebufferTexture2D: *const fn (u32, u32, u32, u32, i32) callconv(.c) void,
    glFramebufferRenderbuffer: *const fn (u32, u32, u32, u32) callconv(.c) void,
    glCheckFramebufferStatus: *const fn (u32) callconv(.c) u32,
    glGenRenderbuffers: *const fn (i32, *u32) callconv(.c) void,
    glDeleteRenderbuffers: *const fn (i32, *const u32) callconv(.c) void,
    glBindRenderbuffer: *const fn (u32, u32) callconv(.c) void,
    glRenderbufferStorage: *const fn (u32, u32, i32, i32) callconv(.c) void,
    glCreateShader: *const fn (u32) callconv(.c) u32,
    glShaderSource: *const fn (u32, i32, [*]const Name, ?[*]const i32) callconv(.c) void,
    glCompileShader: *const fn (u32) callconv(.c) void,
    glGetShaderiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glDeleteShader: *const fn (u32) callconv(.c) void,
    glCreateProgram: *const fn () callconv(.c) u32,
    glDeleteProgram: *const fn (u32) callconv(.c) void,
    glAttachShader: *const fn (u32, u32) callconv(.c) void,
    glLinkProgram: *const fn (u32) callconv(.c) void,
    glGetProgramiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glUseProgram: *const fn (u32) callconv(.c) void,
    glGetUniformLocation: *const fn (u32, Name) callconv(.c) i32,
    glUniform1i: *const fn (i32, i32) callconv(.c) void,
    glUniform1f: *const fn (i32, f32) callconv(.c) void,
    glUniform3f: *const fn (i32, f32, f32, f32) callconv(.c) void,
    glUniform2f: *const fn (i32, f32, f32) callconv(.c) void,
    glUniform4f: *const fn (i32, f32, f32, f32, f32) callconv(.c) void,
    glGenBuffers: *const fn (i32, *u32) callconv(.c) void,
    glDeleteBuffers: *const fn (i32, *const u32) callconv(.c) void,
    glBindBuffer: *const fn (u32, u32) callconv(.c) void,
    glBufferData: *const fn (u32, isize, ?*const anyopaque, u32) callconv(.c) void,
    glVertexAttribPointer: *const fn (u32, i32, u32, u8, i32, usize) callconv(.c) void,
    glEnableVertexAttribArray: *const fn (u32) callconv(.c) void,
    glDrawArrays: *const fn (u32, i32, i32) callconv(.c) void,
    glEnable: *const fn (u32) callconv(.c) void,
    glDisable: *const fn (u32) callconv(.c) void,
    glBlendFunc: *const fn (u32, u32) callconv(.c) void,
    glViewport: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glScissor: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glClearColor: *const fn (f32, f32, f32, f32) callconv(.c) void,
    glClear: *const fn (u32) callconv(.c) void,
    glBlitFramebuffer: *const fn (i32, i32, i32, i32, i32, i32, i32, i32, u32, u32) callconv(.c) void,
    glReadPixels: *const fn (i32, i32, i32, i32, u32, u32, *anyopaque) callconv(.c) void,
    glFlush: *const fn () callconv(.c) void,
    glFinish: *const fn () callconv(.c) void,
    // Not every driver has these.
    eglQueryDmaBufFormatsEXT: ?*const fn (Handle, i32, ?[*]u32, *i32) callconv(.c) u32,
    eglQueryDmaBufModifiersEXT: ?*const fn (Handle, u32, i32, ?[*]u64, ?[*]u32, *i32) callconv(.c) u32,
    eglCreateSyncKHR: ?*const fn (Handle, u32, ?[*]const i32) callconv(.c) Handle,
    eglDestroySyncKHR: ?*const fn (Handle, Handle) callconv(.c) u32,
    eglDupNativeFenceFDANDROID: ?*const fn (Handle, Handle) callconv(.c) i32,
    eglQueryDisplayAttribEXT: ?*const fn (Handle, i32, *isize) callconv(.c) u32,
    eglQueryDeviceStringEXT: ?*const fn (Handle, i32) callconv(.c) ?Name,
    glGetGraphicsResetStatusEXT: ?*const fn () callconv(.c) u32,

    /// Opens the driver. It stays open until the program ends: drivers don't like to be closed.
    pub fn load() error{NoDriver}!Functions {
        const lib = open("libEGL.so.1") orelse return error.NoDriver;
        var f: Functions = undefined;
        f.eglGetProcAddress = @ptrCast(@alignCast(dlsym(lib, "eglGetProcAddress") orelse return error.NoDriver));
        const info = @typeInfo(Functions).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            if (comptime std.mem.eql(u8, name, "eglGetProcAddress")) continue;
            const found = f.eglGetProcAddress(name);
            @field(f, name) = if (@typeInfo(T) == .optional) @ptrCast(@alignCast(found)) else @ptrCast(@alignCast(found orelse return error.NoDriver));
        }
        return f;
    }
};

/// The library that makes pictures which the card, the screen and other programs can all reach.
pub const Gbm = struct {
    gbm_create_device: *const fn (i32) callconv(.c) Handle,
    gbm_device_destroy: *const fn (Handle) callconv(.c) void,
    gbm_bo_create_with_modifiers2: *const fn (Handle, u32, u32, u32, [*]const u64, c_uint, u32) callconv(.c) Handle,
    gbm_bo_create: *const fn (Handle, u32, u32, u32, u32) callconv(.c) Handle,
    gbm_bo_destroy: *const fn (Handle) callconv(.c) void,
    gbm_bo_get_plane_count: *const fn (Handle) callconv(.c) c_int,
    gbm_bo_get_modifier: *const fn (Handle) callconv(.c) u64,
    gbm_bo_get_stride_for_plane: *const fn (Handle, c_int) callconv(.c) u32,
    gbm_bo_get_offset: *const fn (Handle, c_int) callconv(.c) u32,
    gbm_bo_get_handle_for_plane: *const fn (Handle, c_int) callconv(.c) u64,
    gbm_bo_get_fd_for_plane: *const fn (Handle, c_int) callconv(.c) c_int,

    pub fn load() error{NoDriver}!Gbm {
        const lib = open("libgbm.so.1") orelse return error.NoDriver;
        var f: Gbm = undefined;
        inline for (@typeInfo(Gbm).@"struct".field_names) |name| {
            @field(f, name) = @ptrCast(@alignCast(dlsym(lib, name) orelse return error.NoDriver));
        }
        return f;
    }
};

extern "c" fn dlopen(name: Name, flags: c_int) Handle;
extern "c" fn dlsym(lib: Handle, name: Name) Handle;
extern "c" fn setenv(name: Name, value: Name, replace: c_int) c_int;

fn open(name: Name) Handle {
    const now_and_local = 2;
    return dlopen(name, now_and_local);
}

/// NVIDIA's part of EGL alone: with every maker's part loaded, tens of megabytes stay unused. Only
/// this program sees the setting; apps get the environment as it was.
pub fn onlyNvidia() void {
    const path = "/usr/share/glvnd/egl_vendor.d/10_nvidia.json";
    _ = sys.stat(path, true) catch return;
    _ = setenv("__EGL_VENDOR_LIBRARY_FILENAMES", path, 0);
}

/// Whether a driver's list of extras has this one.
pub fn has(list: ?Name, want: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, std.mem.span(list orelse return false), ' ');
    while (it.next()) |name| if (std.mem.eql(u8, name, want)) return true;
    return false;
}
