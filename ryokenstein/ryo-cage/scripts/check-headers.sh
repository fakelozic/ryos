#!/bin/sh
# Compares the numbers and struct sizes in src/drm.zig, sync.zig, gl.zig, card.zig, input.zig and
# keyboard.zig with the headers of the kernel, EGL, GLES, GBM, libinput and libxkbcommon.
set -eu
cd "$(dirname "$0")/.."
rm -rf out/headers && mkdir -p out/headers && : > out/headers/none.zig && cp -r src out/headers/src && sed -i 's/^const known/pub const known/' out/headers/src/card.zig
cat > out/headers/c.c <<'C'
#include <stdio.h>
#include <stddef.h>
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <drm/drm_fourcc.h>
#include <linux/sync_file.h>
#include <gbm.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl32.h>
#include <GLES2/gl2ext.h>
#include <linux/input.h>
#include <libinput.h>
#include <xkbcommon/xkbcommon.h>
#define P(n, r) printf("%s %lu\n", #n, (unsigned long)(r))
int main(void) {
  P(version, DRM_IOCTL_VERSION); P(get_cap, DRM_IOCTL_GET_CAP); P(set_client_cap, DRM_IOCTL_SET_CLIENT_CAP);
  P(set_master, DRM_IOCTL_SET_MASTER);
  P(resources, DRM_IOCTL_MODE_GETRESOURCES); P(encoder, DRM_IOCTL_MODE_GETENCODER); P(connector, DRM_IOCTL_MODE_GETCONNECTOR);
  P(property, DRM_IOCTL_MODE_GETPROPERTY); P(remove_fb, DRM_IOCTL_MODE_RMFB); P(create_dumb, DRM_IOCTL_MODE_CREATE_DUMB);
  P(map_dumb, DRM_IOCTL_MODE_MAP_DUMB); P(destroy_dumb, DRM_IOCTL_MODE_DESTROY_DUMB); P(planes, DRM_IOCTL_MODE_GETPLANERESOURCES);
  P(plane, DRM_IOCTL_MODE_GETPLANE); P(add_fb, DRM_IOCTL_MODE_ADDFB2); P(properties, DRM_IOCTL_MODE_OBJ_GETPROPERTIES);
  P(atomic, DRM_IOCTL_MODE_ATOMIC); P(create_blob, DRM_IOCTL_MODE_CREATEPROPBLOB); P(destroy_blob, DRM_IOCTL_MODE_DESTROYPROPBLOB);
  P(Mode, sizeof(struct drm_mode_modeinfo)); P(Enum, sizeof(struct drm_mode_property_enum)); P(FlipEvent, sizeof(struct drm_event_vblank));
  P(mode_name, offsetof(struct drm_mode_modeinfo, name)); P(connector_connection, offsetof(struct drm_mode_get_connector, connection));
  P(plane_formats, offsetof(struct drm_mode_get_plane, format_type_ptr)); P(fb_modifiers, offsetof(struct drm_mode_fb_cmd2, modifier));
  P(atomic_values, offsetof(struct drm_mode_atomic, prop_values_ptr)); P(dumb_size, offsetof(struct drm_mode_create_dumb, size));
  P(property_name, offsetof(struct drm_mode_get_property, name)); P(flip_crtc, offsetof(struct drm_event_vblank, crtc_id));
  P(device_added, LIBINPUT_EVENT_DEVICE_ADDED); P(device_removed, LIBINPUT_EVENT_DEVICE_REMOVED); P(key, LIBINPUT_EVENT_KEYBOARD_KEY);
  P(motion, LIBINPUT_EVENT_POINTER_MOTION); P(motion_absolute, LIBINPUT_EVENT_POINTER_MOTION_ABSOLUTE); P(button, LIBINPUT_EVENT_POINTER_BUTTON);
  P(scroll_wheel, LIBINPUT_EVENT_POINTER_SCROLL_WHEEL); P(scroll_finger, LIBINPUT_EVENT_POINTER_SCROLL_FINGER);
  P(scroll_continuous, LIBINPUT_EVENT_POINTER_SCROLL_CONTINUOUS); P(axis_down, LIBINPUT_POINTER_AXIS_SCROLL_VERTICAL);
  P(axis_sideways, LIBINPUT_POINTER_AXIS_SCROLL_HORIZONTAL); P(pressed, LIBINPUT_KEY_STATE_PRESSED + LIBINPUT_BUTTON_STATE_PRESSED - 1);
  P(constant_speed, LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT); P(own_speed, LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE); P(typing_on, LIBINPUT_CONFIG_DWT_ENABLED); P(critical, XKB_LOG_LEVEL_CRITICAL); P(tap_on, LIBINPUT_CONFIG_TAP_ENABLED); P(lights, LIBINPUT_LED_NUM_LOCK | LIBINPUT_LED_CAPS_LOCK << 4 | LIBINPUT_LED_SCROLL_LOCK << 8);
  P(Interface, sizeof(struct libinput_interface)); P(backspace, KEY_BACKSPACE); P(right_alt, KEY_RIGHTALT); P(left_button, BTN_LEFT);
  P(text_v1, XKB_KEYMAP_FORMAT_TEXT_V1); P(mods_down, XKB_STATE_MODS_DEPRESSED); P(mods_latched, XKB_STATE_MODS_LATCHED);
  P(mods_locked, XKB_STATE_MODS_LOCKED); P(layout_effective, XKB_STATE_LAYOUT_EFFECTIVE); P(Names, sizeof(struct xkb_rule_names));
  P(names_options, offsetof(struct xkb_rule_names, options)); P(up_down, XKB_KEY_UP | XKB_KEY_DOWN << 4);
  P(egl_platform_gbm, EGL_PLATFORM_GBM_KHR);
  P(egl_platform_surfaceless, EGL_PLATFORM_SURFACELESS_MESA);
  P(egl_none, EGL_NONE);
  P(egl_extensions, EGL_EXTENSIONS);
  P(egl_es_api, EGL_OPENGL_ES_API);
  P(egl_major, EGL_CONTEXT_MAJOR_VERSION);
  P(egl_reset_strategy, EGL_CONTEXT_OPENGL_RESET_NOTIFICATION_STRATEGY);
  P(egl_lose_context, EGL_LOSE_CONTEXT_ON_RESET);
  P(egl_purge_is_loss, EGL_GENERATE_RESET_ON_VIDEO_MEMORY_PURGE_NV);
  P(egl_priority, EGL_CONTEXT_PRIORITY_LEVEL_IMG);
  P(egl_priority_high, EGL_CONTEXT_PRIORITY_HIGH_IMG);
  P(egl_height, EGL_HEIGHT);
  P(egl_width, EGL_WIDTH);
  P(egl_linux_dma_buf, EGL_LINUX_DMA_BUF_EXT);
  P(egl_fourcc, EGL_LINUX_DRM_FOURCC_EXT);
  P(egl_native_fence, EGL_SYNC_NATIVE_FENCE_ANDROID);
  P(egl_device, EGL_DEVICE_EXT);
  P(egl_render_node, EGL_DRM_RENDER_NODE_FILE_EXT);
  P(gl_texture0, GL_TEXTURE0); P(gl_rgb10_a2, GL_RGB10_A2); P(gl_linear_mipmap_nearest, GL_LINEAR_MIPMAP_NEAREST);
  P(gl_texture_2d, GL_TEXTURE_2D);
  P(gl_framebuffer, GL_FRAMEBUFFER);
  P(gl_renderbuffer, GL_RENDERBUFFER);
  P(gl_color_attachment, GL_COLOR_ATTACHMENT0);
  P(gl_framebuffer_complete, GL_FRAMEBUFFER_COMPLETE);
  P(gl_rgba8, GL_RGBA8);
  P(gl_bgra8, GL_BGRA8_EXT);
  P(gl_bgra, GL_BGRA_EXT);
  P(gl_rgba, GL_RGBA);
  P(gl_unsigned_byte, GL_UNSIGNED_BYTE);
  P(gl_float, GL_FLOAT);
  P(gl_min_filter, GL_TEXTURE_MIN_FILTER);
  P(gl_mag_filter, GL_TEXTURE_MAG_FILTER);
  P(gl_wrap_s, GL_TEXTURE_WRAP_S);
  P(gl_wrap_t, GL_TEXTURE_WRAP_T);
  P(gl_nearest, GL_NEAREST);
  P(gl_linear, GL_LINEAR); P(gl_linear_mipmap_linear, GL_LINEAR_MIPMAP_LINEAR);
  P(gl_clamp_to_edge, GL_CLAMP_TO_EDGE);
  P(gl_unpack_row_length, GL_UNPACK_ROW_LENGTH);
  P(gl_blend, GL_BLEND);
  P(gl_scissor_test, GL_SCISSOR_TEST);
  P(gl_dither, GL_DITHER);
  P(gl_one, GL_ONE);
  P(gl_one_minus_src_alpha, GL_ONE_MINUS_SRC_ALPHA);
  P(gl_color_buffer, GL_COLOR_BUFFER_BIT);
  P(gl_triangles, GL_TRIANGLES);
  P(gl_array_buffer, GL_ARRAY_BUFFER);
  P(gl_stream_draw, GL_STREAM_DRAW);
  P(gl_vertex_shader, GL_VERTEX_SHADER);
  P(gl_fragment_shader, GL_FRAGMENT_SHADER);
  P(gl_compile_status, GL_COMPILE_STATUS);
  P(gl_link_status, GL_LINK_STATUS);
  P(gl_texture_swizzle_a, GL_TEXTURE_SWIZZLE_A);
  P(gl_renderer, GL_RENDERER);
  P(gl_extensions, GL_EXTENSIONS);
  P(gl_max_texture_size, GL_MAX_TEXTURE_SIZE);
  P(gbm_scanout, GBM_BO_USE_SCANOUT); P(gbm_rendering, GBM_BO_USE_RENDERING);
  P(sync_create, DRM_IOCTL_SYNCOBJ_CREATE); P(sync_destroy, DRM_IOCTL_SYNCOBJ_DESTROY); P(sync_export_fd, DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD); P(sync_import_fd, DRM_IOCTL_SYNCOBJ_FD_TO_HANDLE);
  P(sync_transfer, DRM_IOCTL_SYNCOBJ_TRANSFER); P(sync_signal, DRM_IOCTL_SYNCOBJ_TIMELINE_SIGNAL); P(sync_event_fd, DRM_IOCTL_SYNCOBJ_EVENTFD); P(sync_file_info, SYNC_IOC_FILE_INFO);
  P(fence_file, DRM_SYNCOBJ_FD_TO_HANDLE_FLAGS_IMPORT_SYNC_FILE); P(FenceInfo, sizeof(struct sync_fence_info)); P(fence_at, offsetof(struct sync_fence_info, timestamp_ns)); P(info_fences, offsetof(struct sync_file_info, sync_fence_info));
  P(get_blob, DRM_IOCTL_MODE_GETPROPBLOB); P(FormatBlob, sizeof(struct drm_format_modifier_blob)); P(FormatModifier, sizeof(struct drm_format_modifier)); P(modifier_at, offsetof(struct drm_format_modifier, modifier));
  P(modifiers_at, offsetof(struct drm_format_modifier_blob, modifiers_offset)); P(cap_modifiers, DRM_CAP_ADDFB2_MODIFIERS); P(use_modifiers, DRM_MODE_FB_MODIFIERS); P(unknown_modifier, DRM_FORMAT_MOD_INVALID);
  P(plane0, EGL_DMA_BUF_PLANE0_FD_EXT); P(plane0_offset, EGL_DMA_BUF_PLANE0_OFFSET_EXT); P(plane0_pitch, EGL_DMA_BUF_PLANE0_PITCH_EXT); P(plane0_modifier, EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT); P(plane0_high, EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT);
  P(plane1, EGL_DMA_BUF_PLANE1_FD_EXT); P(plane1_offset, EGL_DMA_BUF_PLANE1_OFFSET_EXT); P(plane1_pitch, EGL_DMA_BUF_PLANE1_PITCH_EXT); P(plane1_modifier, EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT); P(plane1_high, EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT);
  P(plane2, EGL_DMA_BUF_PLANE2_FD_EXT); P(plane2_offset, EGL_DMA_BUF_PLANE2_OFFSET_EXT); P(plane2_pitch, EGL_DMA_BUF_PLANE2_PITCH_EXT); P(plane2_modifier, EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT); P(plane2_high, EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT);
  P(plane3, EGL_DMA_BUF_PLANE3_FD_EXT); P(plane3_offset, EGL_DMA_BUF_PLANE3_OFFSET_EXT); P(plane3_pitch, EGL_DMA_BUF_PLANE3_PITCH_EXT); P(plane3_modifier, EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT); P(plane3_high, EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT);
  P(format_AR24, DRM_FORMAT_ARGB8888);
  P(format_XR24, DRM_FORMAT_XRGB8888);
  P(format_AB24, DRM_FORMAT_ABGR8888);
  P(format_XB24, DRM_FORMAT_XBGR8888);
  P(format_AR30, DRM_FORMAT_ARGB2101010);
  P(format_XR30, DRM_FORMAT_XRGB2101010);
  P(format_AB30, DRM_FORMAT_ABGR2101010);
  P(format_XB30, DRM_FORMAT_XBGR2101010);
  P(format_AB4H, DRM_FORMAT_ABGR16161616F);
  P(format_XB4H, DRM_FORMAT_XBGR16161616F);
  P(format_RG16, DRM_FORMAT_RGB565);
}
C
cat > out/headers/src/z.zig <<'Z'
const std = @import("std");
const drm = @import("drm.zig");
const input = @import("input.zig");
const keyboard = @import("keyboard.zig");
const gl = @import("gl.zig");
const sync = @import("sync.zig");
const card = @import("card.zig");
pub fn main() void {
    const r = drm.request;
    inline for (@typeInfo(r).@"struct".decl_names) |n| {
        if (comptime @TypeOf(@field(r, n)) == u32 or @TypeOf(@field(r, n)) == comptime_int) p(n, @field(r, n));
    }
    p("Mode", @sizeOf(drm.Mode));
    p("Enum", @sizeOf(drm.Enum));
    p("FlipEvent", @sizeOf(drm.FlipEvent));
    p("mode_name", @offsetOf(drm.Mode, "name"));
    p("connector_connection", @offsetOf(drm.GetConnector, "connection"));
    p("plane_formats", @offsetOf(drm.GetPlane, "formats"));
    p("fb_modifiers", @offsetOf(drm.AddFb, "modifiers"));
    p("atomic_values", @offsetOf(drm.Atomic, "values"));
    p("dumb_size", @offsetOf(drm.CreateDumb, "size"));
    p("property_name", @offsetOf(drm.GetProperty, "name"));
    p("flip_crtc", @offsetOf(drm.FlipEvent, "crtc_id"));
    inline for (@typeInfo(input.kind).@"struct".decl_names) |n| p(n, @field(input.kind, n));
    p("axis_down", input.axis_down);
    p("axis_sideways", input.axis_sideways);
    p("pressed", input.pressed);
    p("constant_speed", input.constant_speed);
    p("own_speed", input.quicker_when_fast);
    p("typing_on", 1);
    p("critical", keyboard.log_critical);
    p("tap_on", 1);
    p("lights", 1 | 2 << 4 | 4 << 8);
    p("Interface", @sizeOf(input.Interface));
    p("backspace", input.key_backspace);
    p("right_alt", input.key_right_alt);
    p("left_button", 0x110);
    p("text_v1", keyboard.text_v1);
    p("mods_down", keyboard.mods_down);
    p("mods_latched", keyboard.mods_latched);
    p("mods_locked", keyboard.mods_locked);
    p("layout_effective", keyboard.layout_effective);
    p("Names", @sizeOf(keyboard.Names));
    p("names_options", @offsetOf(keyboard.Names, "options"));
    p("up_down", 0 | 1 << 4);
    inline for (.{ gl.egl, gl.gl, gl.gbm }, .{ "egl_", "gl_", "gbm_" }) |S, first| inline for (@typeInfo(S).@"struct".decl_names) |n| {
        if (comptime !std.mem.startsWith(u8, n, "plane")) p(first ++ n, @field(S, n));
    };
    inline for (@typeInfo(sync.request).@"struct".decl_names) |n| p("sync_" ++ n, @field(sync.request, n));
    p("fence_file", sync.fence_file);
    p("FenceInfo", @sizeOf(sync.FenceInfo));
    p("fence_at", @offsetOf(sync.FenceInfo, "at"));
    p("info_fences", @offsetOf(sync.FileInfo, "fences"));
    p("FormatBlob", @sizeOf(drm.FormatBlob));
    p("FormatModifier", @sizeOf(drm.FormatModifier));
    p("modifier_at", @offsetOf(drm.FormatModifier, "modifier"));
    p("modifiers_at", @offsetOf(drm.FormatBlob, "modifiers"));
    p("cap_modifiers", drm.cap.modifiers);
    p("use_modifiers", drm.fb_modifiers);
    p("unknown_modifier", card.unknown_modifier);
    inline for (0..4) |i| {
        const n = std.fmt.comptimePrint("plane{d}", .{i});
        p(n, gl.egl.plane[i]);
        p(n ++ "_offset", gl.egl.plane[i] + 1);
        p(n ++ "_pitch", gl.egl.plane[i] + 2);
        p(n ++ "_modifier", gl.egl.plane_modifier[i]);
        p(n ++ "_high", gl.egl.plane_modifier[i] + 1);
    }
    for (card.known) |k| std.debug.print("format_{s} {d}\n", .{ std.mem.asBytes(&k.fourcc), k.fourcc });
}
fn p(n: []const u8, v: usize) void {
    std.debug.print("{s} {d}\n", .{ n, v });
}
Z
zig cc -o out/headers/c out/headers/c.c $(pkg-config --cflags libinput xkbcommon) && out/headers/c | sort > out/headers/c.txt
zig build-exe -femit-bin=out/headers/z -lc -linput -ludev -lxkbcommon --dep zui --dep more -Mroot=out/headers/src/z.zig \
  -Mzui="zig-pkg/$(sed -n 's/.*\.hash = "\(zui-.*\)".*/\1/p' build.zig.zon)/src/zui.zig" -Mmore=out/headers/none.zig
out/headers/z 2>&1 | sort > out/headers/z.txt
wc -l < out/headers/c.txt
diff out/headers/c.txt out/headers/z.txt && echo "all the same"
