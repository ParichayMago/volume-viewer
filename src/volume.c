#include "volume.h"

#include <math.h>
#include <string.h>

#define VOLUME_ERROR g_quark_from_static_string("volume-error")

/* The sidecar is a flat JSON object, so finding `"key":` is enough; returns
 * the first non-blank character of the value. */
static const char *find_value(const char *json, const char *key)
{
    g_autofree char *quoted = g_strdup_printf("\"%s\"", key);
    const char *p = json;

    while ((p = strstr(p, quoted)) != NULL) {
        p += strlen(quoted);
        while (g_ascii_isspace(*p))
            p++;
        if (*p == ':') {
            p++;
            while (g_ascii_isspace(*p))
                p++;
            return p;
        }
    }
    return NULL;
}

static gboolean read_numbers(const char *json, const char *key, double *out, int count)
{
    const char *p = find_value(json, key);

    if (p == NULL || *p != '[')
        return FALSE;
    p++;
    for (int i = 0; i < count; i++) {
        char *end;

        out[i] = g_ascii_strtod(p, &end);
        if (end == p)
            return FALSE;
        p = end;
        while (g_ascii_isspace(*p))
            p++;
        if (*p != (i == count - 1 ? ']' : ','))
            return FALSE;
        p++;
    }
    return TRUE;
}

static char *read_string(const char *json, const char *key)
{
    const char *p = find_value(json, key);
    const char *end;

    if (p == NULL || *p != '"')
        return NULL;
    p++;
    end = strchr(p, '"');
    return end ? g_strndup(p, end - p) : NULL;
}

Volume *volume_load(const char *path, GError **error)
{
    g_autofree char *meta_path = NULL;
    g_autofree char *raw_path = NULL;
    g_autofree char *json = NULL;
    g_autofree char *type = NULL;
    g_autofree char *contents = NULL;
    double dims[3], spacing[3];
    gsize length, expected;
    Volume *vol;

    if (g_str_has_suffix(path, ".json")) {
        meta_path = g_strdup(path);
    } else {
        const char *dot = strrchr(path, '.');
        const char *slash = strrchr(path, '/');
        gsize stem = (dot && (!slash || dot > slash)) ? (gsize)(dot - path) : strlen(path);

        meta_path = g_strdup_printf("%.*s.json", (int)stem, path);
        raw_path = g_strdup(path);
    }

    if (!g_file_get_contents(meta_path, &json, NULL, error))
        return NULL;

    if (!read_numbers(json, "dimensions", dims, 3)) {
        g_set_error(error, VOLUME_ERROR, 0, "%s: missing or malformed \"dimensions\"", meta_path);
        return NULL;
    }
    for (int i = 0; i < 3; i++) {
        if (dims[i] < 1 || dims[i] > 4096 || dims[i] != (int)dims[i]) {
            g_set_error(error, VOLUME_ERROR, 0, "%s: unsupported dimension %g", meta_path, dims[i]);
            return NULL;
        }
    }

    type = read_string(json, "type");
    if (type != NULL && strcmp(type, "uint8") != 0) {
        g_set_error(error, VOLUME_ERROR, 0, "%s: unsupported voxel type \"%s\" (only uint8)",
                    meta_path, type);
        return NULL;
    }

    if (!read_numbers(json, "spacing_mm", spacing, 3) ||
        !(spacing[0] > 0 && spacing[1] > 0 && spacing[2] > 0))
        spacing[0] = spacing[1] = spacing[2] = 1.0;

    if (raw_path == NULL) {
        g_autofree char *file = read_string(json, "file");
        g_autofree char *dir = g_path_get_dirname(meta_path);

        if (file == NULL) {
            g_set_error(error, VOLUME_ERROR, 0, "%s: missing \"file\"", meta_path);
            return NULL;
        }
        raw_path = g_build_filename(dir, file, NULL);
    }

    if (!g_file_get_contents(raw_path, &contents, &length, error))
        return NULL;

    expected = (gsize)dims[0] * (gsize)dims[1] * (gsize)dims[2];
    if (length != expected) {
        g_set_error(error, VOLUME_ERROR, 0,
                    "%s: is %" G_GSIZE_FORMAT " bytes, but %gx%gx%g uint8 voxels need %" G_GSIZE_FORMAT,
                    raw_path, length, dims[0], dims[1], dims[2], expected);
        return NULL;
    }

    vol = g_new0(Volume, 1);
    vol->nx = (int)dims[0];
    vol->ny = (int)dims[1];
    vol->nz = (int)dims[2];
    memcpy(vol->spacing, spacing, sizeof spacing);
    vol->data = (guint8 *)g_steal_pointer(&contents);
    vol->min = 255;
    vol->max = 0;
    for (gsize i = 0; i < expected; i++) {
        vol->min = MIN(vol->min, vol->data[i]);
        vol->max = MAX(vol->max, vol->data[i]);
    }
    return vol;
}

void volume_free(Volume *vol)
{
    if (vol == NULL)
        return;
    g_free(vol->data);
    g_free(vol);
}

/* How far the extreme settings go. They are kept moderate so that the curve's
 * slope stays well above zero everywhere. */
#define BRIGHTNESS_LIFT 3.0 /* brightest is 3x as steep at black, lifting mid-grey to 75% */
#define BRIGHTNESS_DIM 0.5  /* darkest dims white to 50% grey */
#define CONTRAST_SQUEEZE 0.4 /* lowest contrast is 60% as steep at white, dimming it to 80% */
#define CONTRAST_STEEPEN 1.5 /* highest contrast is 2.5x as steep in the midtones */

/* Bends 0..1 downwards, keeping the ends fixed; slope 1/s at 0 and s at 1. */
static double bend(double x, double s)
{
    return x / (x + s * (1.0 - x));
}

/* Maps a normalised intensity (0 = volume minimum, 1 = maximum) to 0..1. */
static double tone(double t, int brightness, int contrast)
{
    double b = CLAMP(brightness, -TONE_MAX, TONE_MAX) / (double)TONE_MAX;
    double c = CLAMP(contrast, -TONE_MAX, TONE_MAX) / (double)TONE_MAX;

    /* Brighter lifts the greys between black and white, the midtones most,
     * and leaves black black; each step lifts a grey about as far as the one
     * before. Darker scales everything towards black. Neither pushes any
     * value past the end of the range. */
    if (b >= 0)
        t = bend(t, pow(BRIGHTNESS_LIFT, -b));
    else
        t *= 1.0 + b * BRIGHTNESS_DIM;

    /* Less contrast leaves black black and pulls the greys down towards it,
     * the brighter the further, so that they crowd together and none rises;
     * the slope falls evenly from 1 at black. More contrast is an S-curve
     * that spreads the midtones without flattening the ends. */
    if (c <= 0)
        return t * (1.0 + c * CONTRAST_SQUEEZE * 0.5 * t);
    if (t <= 0.5)
        return 0.5 * bend(2.0 * t, 1.0 + c * CONTRAST_STEEPEN);
    return 1.0 - 0.5 * bend(2.0 * (1.0 - t), 1.0 + c * CONTRAST_STEEPEN);
}

void volume_tone_lut(const Volume *vol, int brightness, int contrast, guint8 lut[256])
{
    int lo = vol->max > vol->min ? vol->min : 0;
    int hi = vol->max > vol->min ? vol->max : 255;

    for (int v = 0; v < 256; v++) {
        double t = CLAMP((v - lo) / (double)(hi - lo), 0.0, 1.0);

        lut[v] = (guint8)(tone(t, brightness, contrast) * 255.0 + 0.5);
    }
}

void volume_fit_slice(const Volume *vol, int width, int height, int *shown_w, int *shown_h)
{
    double fine = MIN(vol->spacing[0], vol->spacing[1]);
    double slice_w = vol->nx * vol->spacing[0];
    double slice_h = vol->ny * vol->spacing[1];
    /* Pixels per unit of spacing at which the slice would fit exactly. */
    double scale = MIN(width / slice_w, height / slice_h);

    /* `zoom` is the pixels across a voxel on its finer axis. Rounding the
     * coarser axis to whole pixels can save up to half a pixel a voxel, so
     * the search starts one above the exact fit. */
    for (int zoom = (int)(scale * fine) + 1; zoom >= 1; zoom--) {
        int w = vol->nx * (int)(zoom * vol->spacing[0] / fine + 0.5);
        int h = vol->ny * (int)(zoom * vol->spacing[1] / fine + 0.5);

        if (w <= width && h <= height) {
            *shown_w = w;
            *shown_h = h;
            return;
        }
    }

    *shown_w = MAX((int)(slice_w * scale + 0.5), 1);
    *shown_h = MAX((int)(slice_h * scale + 0.5), 1);
}

void volume_render_slice(const Volume *vol, int z, const guint8 lut[256], guint32 *pixels, int stride)
{
    for (int y = 0; y < vol->ny; y++) {
        guint32 *row = (guint32 *)((guint8 *)pixels + (gsize)y * stride);

        for (int x = 0; x < vol->nx; x++) {
            guint32 grey = lut[volume_at(vol, x, y, z)];

            row[x] = 0xFF000000u | grey << 16 | grey << 8 | grey;
        }
    }
}
