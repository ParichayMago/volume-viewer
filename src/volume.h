#ifndef VOLUME_H
#define VOLUME_H

#include <glib.h>

typedef struct {
    int nx, ny, nz;
    double spacing[3];
    guint8 min, max;
    guint8 *data; /* x fastest, then y, then z */
} Volume;

/* `path` is either the raw file (metadata is read from the .json next to it)
 * or the .json metadata file itself. */
Volume *volume_load(const char *path, GError **error);
void volume_free(Volume *vol);

static inline guint8 volume_at(const Volume *vol, int x, int y, int z)
{
    return vol->data[(gsize)x + (gsize)vol->nx * ((gsize)y + (gsize)vol->ny * (gsize)z)];
}

/* Brightness and contrast each run from -TONE_MAX to +TONE_MAX; 0 is neutral. */
#define TONE_MAX 10

/* Fills `lut` with the displayed grey for every voxel value. At 0/0 the
 * volume's intensity range is stretched to black..white. No setting clips:
 * the curve keeps rising across the whole range, so voxel values that differ
 * never merge into one grey. */
void volume_tone_lut(const Volume *vol, int brightness, int contrast, guint8 lut[256]);

/* Writes slice `z` as nx*ny grey 0xFFRRGGBB pixels, rows `stride` bytes apart. */
void volume_render_slice(const Volume *vol, int z, const guint8 lut[256], guint32 *pixels, int stride);

#endif
