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

/* The slices the viewer shows side by side. An axial slice has x across and y
 * down, and there is one for every z. A coronal slice has x across and z up,
 * so that the first axial slice is its bottom row, and there is one for
 * every y. */
typedef enum { VIEW_AXIAL, VIEW_CORONAL, VIEW_COUNT } View;

/* The number of slices `view` has. */
int volume_view_slices(const Volume *vol, View view);

/* The voxels across and down a slice of `view`. */
void volume_view_size(const Volume *vol, View view, int *columns, int *rows);

/* Every row of a slice of `view` is where one slice of the other view cuts
 * through it. Given the row, this returns that slice of the other view; given
 * a slice of the other view, it returns the row. */
int volume_view_cross(const Volume *vol, View view, int row_or_slice);

/* Gives the size in pixels of the volume along x, y and z at which the axial
 * slice (x by y) and the coronal slice (x by z) are shown, each in an area of
 * its own of `width` x `height` pixels: the largest at which both slices fit
 * whole and every voxel is the same whole number of pixels along each axis in
 * both. With equal spacing voxels are square; otherwise they are the whole
 * numbers of pixels nearest the voxel's shape. An area too small for one
 * pixel a voxel gets the slices whole all the same, at less than that. */
void volume_fit(const Volume *vol, int width, int height, int shown[3]);

/* Writes slice `index` of `view` as columns*rows grey 0xFFRRGGBB pixels, rows
 * `stride` bytes apart. */
void volume_render_view(const Volume *vol, View view, int index, const guint8 lut[256], guint32 *pixels,
                        int stride);

#endif
