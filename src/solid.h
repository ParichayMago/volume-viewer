#ifndef SOLID_H
#define SOLID_H

#include <glib.h>

#include "volume.h"

/* The 3D view shows the volume from outside as solid shapes: whatever is
 * brighter than SOLID_LEVEL of the way from the volume's darkest value to its
 * brightest is solid, and the rest is empty and seen through. */
#define SOLID_LEVEL 0.25

/* The light is fixed, off to one side of the viewer, and stays there while
 * the volume turns. Where a shape's surface faces away from the light it has
 * SOLID_SHADE of its voxels' grey, counted from the volume's darkest value,
 * and the light adds up to SOLID_LIGHT of that grey where the surface faces
 * it squarely. The light is dim: the two together are short of the voxels'
 * own grey. Shapes keep the order their greys have in the slices: no part of
 * a shape is darker than any part of another whose voxels are less than
 * SOLID_SHADE / (SOLID_SHADE + SOLID_LIGHT) as bright. */
#define SOLID_SHADE 0.55
#define SOLID_LIGHT 0.40

/* Which way the volume is turned: the directions in the volume that point to
 * the right of the screen, up it, and out of it towards the viewer. Each is
 * one millimetre long and square to the other two. */
typedef struct {
    double right[3], up[3], out[3];
} Turn;

/* The turn the 3D view opens with. The volume is seen from in front as in a
 * coronal slice, x across and z up, but from a little to the right and from
 * further above, so that it shows three of its sides. */
void turn_reset(Turn *turn);

/* Turns the volume as a drag on a ball around it would: by `across` radians
 * about the screen's upright axis, the near side going right, and then by
 * `down` radians about its level axis, the near side going down. */
void turn_drag(Turn *turn, double across, double down);

/* Gives where a point of the volume is seen: how far right of the volume's
 * centre and how far below it, and how far it is from the centre towards the
 * viewer, all in millimetres. `place` counts voxels along x, y and z from the
 * volume's first corner, so that the first voxel lies between 0 and 1. */
void turn_project(const Turn *turn, const Volume *vol, const double place[3], double *across, double *down,
                  double *depth);

/* The diameter in millimetres of the ball the volume turns in. The volume
 * fits a square that wide however it is turned. */
double solid_diameter(const Volume *vol);

/* What the 3D view works out once for a volume, which has to outlive it. */
typedef struct Solid Solid;

Solid *solid_new(const Volume *vol);
void solid_free(Solid *solid);

/* Draws the volume's shapes, turned by `turn`, as width x height 0xAARRGGBB
 * pixels, rows `stride` bytes apart, with the volume's centre in the middle
 * and `scale` pixels to a millimetre. A pixel that shows a shape is opaque
 * and has the grey that `lut` gives the shape's voxels, shaded; one that
 * shows none is transparent. With `smooth_edges`, a pixel that an edge runs
 * through is part one side of it and part the other, and where the other is
 * nothing, as transparent as that and its grey scaled to match. */
void solid_render(const Solid *solid, const Turn *turn, const guint8 lut[256], double scale, gboolean smooth_edges,
                  guint32 *pixels, int stride, int width, int height);

#endif
