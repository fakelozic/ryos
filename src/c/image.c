// Image decoding through the system's libjpeg(-turbo) and libpng, for src/image.zig.
//
// It lives in C because libjpeg reports errors by calling error_exit, which must not return:
// the standard answer is setjmp/longjmp, which Zig cannot do. Here a bad file becomes a 0
// return instead of the whole shell exiting. libpng's simplified API needs no such care.
//
// Both return 8-bit RGBA (straight alpha), rows packed, in a buffer the caller frees with
// ryos_image_free.

#include <setjmp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <jpeglib.h>
#include <png.h>

struct jpeg_trap {
    struct jpeg_error_mgr base;
    jmp_buf jump;
};

static void jpeg_fail(j_common_ptr info) {
    struct jpeg_trap *trap = (struct jpeg_trap *)info->err;
    longjmp(trap->jump, 1);
}

static void jpeg_quiet(j_common_ptr info, int level) {
    (void)info;
    (void)level;
}

// Decodes a JPEG. `min_w`/`min_h`: libjpeg may scale down by 1/2, 1/4 or 1/8 while decoding as
// long as the result stays at least this big (0 = full size). Returns 1 on success.
int ryos_jpeg_decode(const uint8_t *data, size_t len, uint32_t min_w, uint32_t min_h,
                     uint8_t **out, uint32_t *w, uint32_t *h) {
    struct jpeg_decompress_struct info;
    struct jpeg_trap trap;
    uint8_t *volatile pixels = NULL;
    *out = NULL;
    info.err = jpeg_std_error(&trap.base);
    trap.base.error_exit = jpeg_fail;
    trap.base.emit_message = jpeg_quiet;
    if (setjmp(trap.jump)) {
        jpeg_destroy_decompress(&info);
        free(pixels);
        return 0;
    }
    jpeg_create_decompress(&info);
    jpeg_mem_src(&info, data, (unsigned long)len);
    if (jpeg_read_header(&info, TRUE) != JPEG_HEADER_OK) longjmp(trap.jump, 1);
    info.out_color_space = JCS_EXT_RGBA;
    unsigned denom = 1;
    while (denom < 8 && min_w > 0 && min_h > 0 &&
           info.image_width / (denom * 2) >= min_w && info.image_height / (denom * 2) >= min_h)
        denom *= 2;
    info.scale_num = 1;
    info.scale_denom = denom;
    jpeg_start_decompress(&info);
    if (info.output_components != 4 || info.output_width == 0 || info.output_height == 0 ||
        info.output_width > 16384 || info.output_height > 16384)
        longjmp(trap.jump, 1);
    size_t stride = (size_t)info.output_width * 4;
    pixels = malloc(stride * info.output_height);
    if (!pixels) longjmp(trap.jump, 1);
    while (info.output_scanline < info.output_height) {
        JSAMPROW row = pixels + stride * info.output_scanline;
        jpeg_read_scanlines(&info, &row, 1);
    }
    jpeg_finish_decompress(&info);
    *w = info.output_width;
    *h = info.output_height;
    jpeg_destroy_decompress(&info);
    *out = pixels;
    return 1;
}

// Decodes a PNG of any kind to RGBA. Refuses images wider or taller than `max_side` before
// allocating anything (an icon's 2 MB file could hold a 100-megapixel picture). Returns 1 on
// success.
int ryos_png_decode(const uint8_t *data, size_t len, uint32_t max_side, uint8_t **out, uint32_t *w, uint32_t *h) {
    png_image image;
    memset(&image, 0, sizeof image);
    image.version = PNG_IMAGE_VERSION;
    *out = NULL;
    if (!png_image_begin_read_from_memory(&image, data, len)) return 0;
    image.format = PNG_FORMAT_RGBA;
    if (image.width == 0 || image.height == 0 || image.width > max_side || image.height > max_side) {
        png_image_free(&image);
        return 0;
    }
    uint8_t *pixels = malloc(PNG_IMAGE_SIZE(image));
    if (!pixels) {
        png_image_free(&image);
        return 0;
    }
    if (!png_image_finish_read(&image, NULL, pixels, 0, NULL)) {
        free(pixels);
        png_image_free(&image);
        return 0;
    }
    *w = image.width;
    *h = image.height;
    *out = pixels;
    return 1;
}

void ryos_image_free(uint8_t *pixels) { free(pixels); }
