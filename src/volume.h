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

/* Gives the size in pixels at which a slice is shown in an area of `width` x
 * `height` pixels: the largest at which the whole slice fits and every voxel
 * is the same whole number of pixels wide and of pixels high. With equal x
 * and y spacing voxels are square; otherwise they are the whole numbers of
 * pixels nearest the voxel's shape. An area too small for one pixel a voxel
 * gets the whole slice all the same, at less than that. */
void volume_fit_slice(const Volume *vol, int width, int height, int *shown_w, int *shown_h);

/* Writes slice `z` as nx*ny grey 0xFFRRGGBB pixels, rows `stride` bytes apart. */
void volume_render_slice(const Volume *vol, int z, const guint8 lut[256], guint32 *pixels, int stride);

#endif
