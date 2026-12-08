// SVG icons through the system's librsvg, for src/appicon.zig.
//
// The icon is drawn straight into the caller's buffer at the exact pixel size asked for, so it
// is as sharp as the SVG allows. librsvg reads gzip-compressed SVG (.svgz) too. The data comes
// from memory with no base file, so an icon can't pull in other files.

#include <stddef.h>
#include <stdint.h>

#include <cairo.h>
#include <librsvg/rsvg.h>

// Renders `data` into `out`: `size` x `size` pixels, cairo's ARGB32 (premultiplied, one
// native-endian u32 per pixel: 0xAARRGGBB, the same as wl_shm's ARGB8888 on little-endian).
// The picture keeps its aspect ratio and is centred (SVG's default preserveAspectRatio).
// `out` must be cleared by the caller. Returns 1 on success.
int ryos_svg_render(const uint8_t *data, size_t len, uint32_t size, uint32_t *out) {
    if (size == 0 || size > 1024) return 0;
    if (cairo_format_stride_for_width(CAIRO_FORMAT_ARGB32, (int)size) != (int)size * 4) return 0;
    GError *error = NULL;
    RsvgHandle *handle = rsvg_handle_new_from_data(data, len, &error);
    if (!handle) {
        if (error) g_error_free(error);
        return 0;
    }
    // A document without a viewBox but with a width and height: render_document scales it by
    // its intrinsic size, so give it a viewport of that shape, fitted into the square.
    double vx = 0, vy = 0, vw = size, vh = size;
    gdouble iw = 0, ih = 0;
    if (rsvg_handle_get_intrinsic_size_in_pixels(handle, &iw, &ih) && iw > 0 && ih > 0) {
        if (iw > ih) {
            vh = size * ih / iw;
            vy = (size - vh) / 2;
        } else if (ih > iw) {
            vw = size * iw / ih;
            vx = (size - vw) / 2;
        }
    }
    cairo_surface_t *surface = cairo_image_surface_create_for_data((unsigned char *)out, CAIRO_FORMAT_ARGB32, (int)size, (int)size, (int)size * 4);
    if (cairo_surface_status(surface) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surface);
        g_object_unref(handle);
        return 0;
    }
    cairo_t *cr = cairo_create(surface);
    RsvgRectangle viewport = {vx, vy, vw, vh};
    gboolean ok = rsvg_handle_render_document(handle, cr, &viewport, &error);
    if (error) g_error_free(error);
    int status = cairo_status(cr) == CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    cairo_surface_flush(surface);
    cairo_surface_destroy(surface);
    g_object_unref(handle);
    return ok && status ? 1 : 0;
}
