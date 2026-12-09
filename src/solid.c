#include "solid.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* The light stays where it is while the volume turns: above the viewer's
 * left shoulder, 25 degrees off the line of sight. These are how far to the
 * right of the screen, up it and out of it towards the viewer the way to the
 * light points. So near the line of sight, the light falls on most of what
 * is in sight, and each side of a shape has a grey that goes by how far it
 * faces the light. From further round, more of the sides in sight would face
 * away from it and be as dark as each other. */
#define LIGHT_RIGHT -0.17
#define LIGHT_UP 0.39
#define LIGHT_OUT 0.91

/* The opening turn, in degrees. It shows three sides of the volume, and of a
 * box in it, each at an angle of its own to the light, which gives each a
 * grey of its own. */
#define OPENING_ACROSS -20.0
#define OPENING_DOWN 30.0

/* How far a ray goes between two looks at the volume near a shape, in voxels:
 * short enough not to pass through the rim of a shape that it only grazes.
 * The stretch in which it meets the shape is then halved RAY_HALVINGS times
 * to find the place. */
#define RAY_STEP 0.25f
#define RAY_HALVINGS 6

/* The furthest that Solid.clear counts. */
#define CLEAR_MAX 255

/* A pixel on the edge of a shape, or on an edge within one, is the average
 * of this many rays through it, which keeps the edge from showing the
 * pixels' corners. It counts as on an edge when it differs from a pixel next
 * to it by more than EDGE_GREY. */
#define EDGE_RAYS 4
#define EDGE_GREY 8

/* How many rows of pixels a thread takes at a time, and the most threads
 * that draw a picture. */
#define ROWS_AT_A_TIME 8
#define MAX_THREADS 16

/* The voxels around a voxel count this much in its smoothed value, along
 * each axis in turn; they add up to 16. */
static const int smoothing[5] = { 1, 4, 6, 4, 1 };

struct Solid {
    const Volume *vol;
    /* Voxels brighter than this are solid. Between voxels the volume has the
     * values in between, and a shape's surface is where they pass this. */
    float level;
    /* Eight voxels next to each other are the corners of a cell, and a cell
     * with a solid corner may have part of a shape in it. For every cell,
     * `clear` is how many cells it is from the nearest of those, counted
     * along the axis on which the two are furthest apart, and 0 for one of
     * them. A ray crosses empty space that many cells at a time. */
    int cells[3];
    guint8 *clear;
    /* The box that holds every cell with a solid corner, counted in voxels
     * from the middle of the first one. Rays meet nothing outside it. */
    float low[3], high[3];
    /* The volume's values 256 times over, each averaged with those around
     * it. A surface faces the way these fall off, which is far smoother
     * than the way the voxels themselves do. */
    guint16 *smooth;
    GThreadPool *threads; /* all but one of the threads that draw a picture */
};

static double dot(const double a[3], const double b[3])
{
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

static void normalise(double v[3])
{
    double length = sqrt(dot(v, v));

    for (int axis = 0; axis < 3; axis++)
        v[axis] /= length;
}

void turn_reset(Turn *turn)
{
    static const Turn front = { { 1, 0, 0 }, { 0, 0, 1 }, { 0, -1, 0 } };

    *turn = front;
    turn_drag(turn, OPENING_ACROSS * G_PI / 180.0, OPENING_DOWN * G_PI / 180.0);
}

void turn_drag(Turn *turn, double across, double down)
{
    double right[3], up[3], out[3];

    for (int axis = 0; axis < 3; axis++) {
        right[axis] = cos(across) * turn->right[axis] + sin(across) * turn->out[axis];
        out[axis] = cos(across) * turn->out[axis] - sin(across) * turn->right[axis];
        up[axis] = cos(down) * turn->up[axis] - sin(down) * out[axis];
    }

    /* Many small turns would add up their rounding and let the three
     * directions drift out of square. */
    normalise(right);
    for (int axis = 0; axis < 3; axis++)
        up[axis] -= dot(up, right) * right[axis];
    normalise(up);
    for (int axis = 0; axis < 3; axis++) {
        turn->right[axis] = right[axis];
        turn->up[axis] = up[axis];
    }
    turn->out[0] = right[1] * up[2] - right[2] * up[1];
    turn->out[1] = right[2] * up[0] - right[0] * up[2];
    turn->out[2] = right[0] * up[1] - right[1] * up[0];
}

void turn_project(const Turn *turn, const Volume *vol, const double place[3], double *across, double *down,
                  double *depth)
{
    const int voxels[3] = { vol->nx, vol->ny, vol->nz };
    double from_centre[3];

    for (int axis = 0; axis < 3; axis++)
        from_centre[axis] = (place[axis] - voxels[axis] / 2.0) * vol->spacing[axis];
    *across = dot(from_centre, turn->right);
    *down = -dot(from_centre, turn->up);
    *depth = dot(from_centre, turn->out);
}

double solid_diameter(const Volume *vol)
{
    const double size[3] = { vol->nx * vol->spacing[0], vol->ny * vol->spacing[1], vol->nz * vol->spacing[2] };

    return sqrt(dot(size, size));
}

/* Smooths along one axis: every voxel of `out` is the sum of the voxels of
 * `in` around it along that axis, weighted, and divided by two `shift`
 * times. Past the volume's sides the outermost voxels count again. */
static void smooth_along(const Volume *vol, int axis, const guint16 *in, guint16 *out, int shift)
{
    const int voxels[3] = { vol->nx, vol->ny, vol->nz };
    const gssize apart = axis == 0 ? 1 : axis == 1 ? vol->nx : (gssize)vol->nx * vol->ny;
    const int last = voxels[axis] - 1;
    gsize i = 0;

    for (int z = 0; z < vol->nz; z++) {
        for (int y = 0; y < vol->ny; y++) {
            for (int x = 0; x < vol->nx; x++, i++) {
                const int here = axis == 0 ? x : axis == 1 ? y : z;
                int sum = shift > 0 ? 1 << (shift - 1) : 0;

                for (int by = -2; by <= 2; by++)
                    sum += smoothing[by + 2] * in[(gssize)i + (CLAMP(here + by, 0, last) - here) * apart];
                out[i] = sum >> shift;
            }
        }
    }
}

/* The picture a thread of the pool is to help draw comes with the task; the
 * pool has nothing of its own. */
static void draw_rows_in_thread(gpointer picture, gpointer unused);

Solid *solid_new(const Volume *vol)
{
    Solid *solid = g_new0(Solid, 1);
    const int voxels[3] = { vol->nx, vol->ny, vol->nz };
    const gsize count = (gsize)vol->nx * vol->ny * vol->nz;
    int first[3] = { G_MAXINT, G_MAXINT, G_MAXINT }, last[3] = { -1, -1, -1 };
    int *cells = solid->cells;
    int others = (int)MIN(g_get_num_processors(), MAX_THREADS) - 1;
    guint16 *scratch;
    gsize cell_count;

    solid->vol = vol;
    solid->level = vol->min + (vol->max - vol->min) * SOLID_LEVEL;

    for (int axis = 0; axis < 3; axis++)
        cells[axis] = MAX(voxels[axis] - 1, 1);
    cell_count = (gsize)cells[0] * cells[1] * cells[2];
    solid->clear = g_malloc(cell_count);
    memset(solid->clear, CLEAR_MAX, cell_count);
    for (int z = 0; z < vol->nz; z++) {
        for (int y = 0; y < vol->ny; y++) {
            for (int x = 0; x < vol->nx; x++) {
                const int corner[3] = { x, y, z };
                int from[3], to[3];

                if (volume_at(vol, x, y, z) <= solid->level)
                    continue;
                /* The voxel is a corner of the cells before and after it. */
                for (int axis = 0; axis < 3; axis++) {
                    from[axis] = MAX(corner[axis] - 1, 0);
                    to[axis] = MIN(corner[axis], cells[axis] - 1);
                    first[axis] = MIN(first[axis], from[axis]);
                    last[axis] = MAX(last[axis], to[axis]);
                }
                for (int cz = from[2]; cz <= to[2]; cz++)
                    for (int cy = from[1]; cy <= to[1]; cy++)
                        for (int cx = from[0]; cx <= to[0]; cx++)
                            solid->clear[cx + (gsize)cells[0] * (cy + (gsize)cells[1] * cz)] = 0;
            }
        }
    }
    for (int axis = 0; axis < 3; axis++) {
        /* The outermost voxels' values reach to the volume's sides, half a
         * voxel beyond their middles. */
        solid->low[axis] = first[axis] == 0 ? -0.5f : first[axis];
        solid->high[axis] = last[axis] == cells[axis] - 1 ? voxels[axis] - 0.5f : last[axis] + 1;
    }

    /* Two passes over the cells, one forwards and one backwards, in each of
     * which a cell is one further than the nearest of its neighbours that
     * the pass has been to. */
    for (int pass = 0; pass < 2; pass++) {
        const int by = pass == 0 ? -1 : 1;

        for (int k = 0; k < cells[2]; k++) {
            const int z = pass == 0 ? k : cells[2] - 1 - k;

            for (int j = 0; j < cells[1]; j++) {
                const int y = pass == 0 ? j : cells[1] - 1 - j;

                for (int i = 0; i < cells[0]; i++) {
                    const int x = pass == 0 ? i : cells[0] - 1 - i;
                    guint8 *here = &solid->clear[x + (gsize)cells[0] * (y + (gsize)cells[1] * z)];
                    int nearest = *here;

                    for (int dz = 0; dz <= 1; dz++) {
                        for (int dy = dz ? -1 : 0; dy <= 1; dy++) {
                            for (int dx = dz || dy ? -1 : 1; dx <= 1; dx++) {
                                const int ox = x + by * dx, oy = y + by * dy, oz = z + by * dz;

                                if (ox < 0 || ox >= cells[0] || oy < 0 || oy >= cells[1] || oz < 0 ||
                                    oz >= cells[2])
                                    continue;
                                nearest = MIN(nearest,
                                              solid->clear[ox + (gsize)cells[0] * (oy + (gsize)cells[1] * oz)] + 1);
                            }
                        }
                    }
                    *here = nearest;
                }
            }
        }
    }

    /* Smoothing along x, y and z in turn makes the values 16, 256 and 4096
     * times as large; the last pass brings them back to 256 times. */
    solid->smooth = g_new(guint16, count);
    scratch = g_new(guint16, count);
    for (gsize i = 0; i < count; i++)
        solid->smooth[i] = vol->data[i];
    smooth_along(vol, 0, solid->smooth, scratch, 0);
    smooth_along(vol, 1, scratch, solid->smooth, 0);
    smooth_along(vol, 2, solid->smooth, scratch, 4);
    g_free(solid->smooth);
    solid->smooth = scratch;

    if (others > 0)
        solid->threads = g_thread_pool_new(draw_rows_in_thread, NULL, others, TRUE, NULL);
    return solid;
}

void solid_free(Solid *solid)
{
    if (solid == NULL)
        return;
    if (solid->threads != NULL)
        g_thread_pool_free(solid->threads, FALSE, TRUE);
    g_free(solid->clear);
    g_free(solid->smooth);
    g_free(solid);
}

/* Gives the value at a place counted in voxels from the middle of the
 * volume's first one: between the middles of voxels, the values between
 * theirs. The outermost voxels' values reach to the volume's sides and
 * beyond. Defined once for the volume's own values and once for the smoothed
 * ones. */
#define DEFINE_VALUE_AT(name, type)                                                                           \
    static inline float name(const Volume *vol, const type *data, float x, float y, float z)                  \
    {                                                                                                         \
        const gsize row = vol->nx, plane = (gsize)vol->nx * vol->ny;                                          \
        const type *corner;                                                                                   \
        gsize dx, dy, dz;                                                                                     \
        float fx, fy, fz, near, far;                                                                          \
        int ix, iy, iz;                                                                                       \
                                                                                                              \
        x = CLAMP(x, 0.0f, (float)(vol->nx - 1));                                                             \
        y = CLAMP(y, 0.0f, (float)(vol->ny - 1));                                                             \
        z = CLAMP(z, 0.0f, (float)(vol->nz - 1));                                                             \
        ix = (int)x;                                                                                          \
        iy = (int)y;                                                                                          \
        iz = (int)z;                                                                                          \
        fx = x - ix;                                                                                          \
        fy = y - iy;                                                                                          \
        fz = z - iz;                                                                                          \
        dx = ix < vol->nx - 1;                                                                                \
        dy = iy < vol->ny - 1 ? row : 0;                                                                      \
        dz = iz < vol->nz - 1 ? plane : 0;                                                                    \
        corner = data + ix + row * iy + plane * iz;                                                           \
                                                                                                              \
        near = (corner[0] * (1 - fx) + corner[dx] * fx) * (1 - fy) +                                          \
               (corner[dy] * (1 - fx) + corner[dy + dx] * fx) * fy;                                           \
        corner += dz;                                                                                         \
        far = (corner[0] * (1 - fx) + corner[dx] * fx) * (1 - fy) +                                           \
              (corner[dy] * (1 - fx) + corner[dy + dx] * fx) * fy;                                            \
        return near * (1 - fz) + far * fz;                                                                    \
    }

DEFINE_VALUE_AT(value_at, guint8)
DEFINE_VALUE_AT(smooth_at, guint16)

/* The value of the voxel a place is in, taking a place beyond the volume's
 * sides for the voxel nearest to it. */
static inline guint8 voxel_near(const Volume *vol, float x, float y, float z)
{
    return volume_at(vol, CLAMP((int)(x + 0.5f), 0, vol->nx - 1), CLAMP((int)(y + 0.5f), 0, vol->ny - 1),
                     CLAMP((int)(z + 0.5f), 0, vol->nz - 1));
}

/* A picture being drawn, and what is the same for every ray of it. Places
 * are counted in voxels from the middle of the volume's first voxel, and
 * distances along a ray in millimetres. */
typedef struct {
    const Solid *solid;
    const guint8 *lut;
    float start[3];  /* where the ray through the middle of the first pixel is level with the volume's centre */
    float across[3]; /* from one pixel's ray to the next one's in the row */
    float down[3];   /* and to the one's in the next row */
    float along[3];  /* a millimetre further along a ray, away from the viewer */
    float light[3];  /* towards the light, a millimetre long */
    float skip;      /* how far along a ray is one voxel, on the axis it crosses voxels fastest */
    float step;      /* how far along a ray is RAY_STEP */

    guint32 *pixels;
    int stride, width, height;
    /* The picture as it was with one ray a pixel, while the pixels on edges
     * are drawn again; NULL before that. */
    const guint32 *rough;

    /* The threads take the rows that come next until there are none left. */
    gint next_row;
    GMutex lock;
    GCond thread_done;
    int threads_at_work;
} Picture;

/* Follows the ray through the given place in the picture, counted in pixels
 * from the middle of the first one, and gives the pixel it shows:
 * transparent where the ray meets nothing solid. */
static guint32 cast_ray(const Picture *picture, float column, float row)
{
    const Solid *solid = picture->solid;
    const Volume *vol = solid->vol;
    const float level = solid->level;
    const float *along = picture->along;
    float from[3], at[3], inward[3], normal[3], slope[3];
    float enters = -G_MAXFLOAT, leaves = G_MAXFLOAT, t, clear_until, length, lit, shade, value;
    int entered_by = 0;
    gboolean last = FALSE;

    for (int axis = 0; axis < 3; axis++) {
        from[axis] = picture->start[axis] + column * picture->across[axis] + row * picture->down[axis];
        if (along[axis] != 0) {
            const float a = (solid->low[axis] - from[axis]) / along[axis];
            const float b = (solid->high[axis] - from[axis]) / along[axis];

            if (MIN(a, b) > enters) {
                enters = MIN(a, b);
                entered_by = axis;
            }
            leaves = MIN(leaves, MAX(a, b));
        } else if (from[axis] < solid->low[axis] || from[axis] > solid->high[axis]) {
            return 0;
        }
    }
    if (enters >= leaves)
        return 0;

    /* The ray is known to be in empty space from `clear_until` to `t`. */
    t = clear_until = enters;
    for (;;) {
        int clear;

        for (int axis = 0; axis < 3; axis++)
            at[axis] = from[axis] + t * along[axis];
        clear = solid->clear[CLAMP((int)at[0], 0, solid->cells[0] - 1) +
                             (gsize)solid->cells[0] * (CLAMP((int)at[1], 0, solid->cells[1] - 1) +
                                                       (gsize)solid->cells[1] *
                                                           CLAMP((int)at[2], 0, solid->cells[2] - 1))];
        if (clear == 0 && value_at(vol, vol->data, at[0], at[1], at[2]) > level)
            break;
        clear_until = t;
        /* Short of the nearest cell with anything in it the ray is still in
         * an empty one. */
        t += clear > 1 ? (clear - 1) * picture->skip : picture->step;
        if (t >= leaves) {
            if (last)
                return 0;
            /* A shape may lie right against the side the ray leaves by. */
            t = leaves;
            last = TRUE;
        }
    }

    if (t > enters) {
        float outside = clear_until, inside = t;

        for (int halving = 0; halving < RAY_HALVINGS; halving++) {
            t = 0.5f * (outside + inside);
            if (value_at(vol, vol->data, from[0] + t * along[0], from[1] + t * along[1], from[2] + t * along[2]) >
                level)
                inside = t;
            else
                outside = t;
        }
        for (int axis = 0; axis < 3; axis++)
            at[axis] = from[axis] + inside * along[axis];

        /* The surface faces the way the values fall off fastest. */
        slope[0] = smooth_at(vol, solid->smooth, at[0] + 1, at[1], at[2]) -
                   smooth_at(vol, solid->smooth, at[0] - 1, at[1], at[2]);
        slope[1] = smooth_at(vol, solid->smooth, at[0], at[1] + 1, at[2]) -
                   smooth_at(vol, solid->smooth, at[0], at[1] - 1, at[2]);
        slope[2] = smooth_at(vol, solid->smooth, at[0], at[1], at[2] + 1) -
                   smooth_at(vol, solid->smooth, at[0], at[1], at[2] - 1);
        length = sqrtf(slope[0] * slope[0] + slope[1] * slope[1] + slope[2] * slope[2]);
    } else {
        length = 0;
    }
    if (length == 0) {
        /* The shape is cut off by the side of the volume that the ray enters
         * by, and that side is its surface there. The same has to do in the
         * odd place where the values around fall off no way at all. */
        for (int axis = 0; axis < 3; axis++)
            slope[axis] = axis == entered_by ? along[axis] : 0;
        length = fabsf(along[entered_by]);
    }

    for (int axis = 0; axis < 3; axis++) {
        inward[axis] = slope[axis] / length;
        /* Voxels that are further apart along an axis slope less along it. */
        normal[axis] = -slope[axis] / (float)vol->spacing[axis];
    }
    length = sqrtf(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]);
    /* A surface is lit by as much as it faces the light, and not at all
     * where it faces away from it. Where two sides of a shape are both lit,
     * the edge between them faces the light more than either and is brighter
     * than both, so the two stay apart even when they are lit alike. */
    lit = (normal[0] * picture->light[0] + normal[1] * picture->light[1] + normal[2] * picture->light[2]) / length;
    shade = SOLID_SHADE + SOLID_LIGHT * MAX(lit, 0.0f);

    /* The shape has the value of its voxels under the surface. Right at the
     * surface the value is only `level`. */
    value = MAX(voxel_near(vol, at[0] + 0.75f * inward[0], at[1] + 0.75f * inward[1], at[2] + 0.75f * inward[2]),
                voxel_near(vol, at[0] + 1.5f * inward[0], at[1] + 1.5f * inward[1], at[2] + 1.5f * inward[2]));
    value = MAX(value, level);
    return 0xFF000000u | 0x010101u * picture->lut[(int)(vol->min + (value - vol->min) * shade + 0.5f)];
}

static inline int grey_of(guint32 pixel)
{
    return pixel & 0xFF;
}

/* Whether two pixels next to each other have an edge between them. */
static inline gboolean edge_between(guint32 a, guint32 b)
{
    return (a ^ b) >> 24 != 0 || abs(grey_of(a) - grey_of(b)) > EDGE_GREY;
}

static void draw_row(const Picture *picture, int row)
{
    /* Where in a pixel its rays go through it, from the pixel's middle: no
     * two of them in line across or down. */
    static const float spread[EDGE_RAYS][2] = {
        { 0.125f, -0.375f }, { 0.375f, 0.125f }, { -0.125f, 0.375f }, { -0.375f, -0.125f }
    };
    const int width = picture->width;
    guint32 *out = (guint32 *)((guint8 *)picture->pixels + (gsize)row * picture->stride);
    const guint32 *rough = picture->rough;

    if (rough == NULL) {
        for (int column = 0; column < width; column++)
            out[column] = cast_ray(picture, column, row);
        return;
    }

    rough += (gsize)row * width;
    for (int column = 0; column < width; column++) {
        const guint32 pixel = rough[column];
        int alpha = 0, grey = 0;

        if (!((column > 0 && edge_between(pixel, rough[column - 1])) ||
              (column < width - 1 && edge_between(pixel, rough[column + 1])) ||
              (row > 0 && edge_between(pixel, rough[column - width])) ||
              (row < picture->height - 1 && edge_between(pixel, rough[column + width]))))
            continue;
        for (int ray = 0; ray < EDGE_RAYS; ray++) {
            const guint32 part = cast_ray(picture, column + spread[ray][0], row + spread[ray][1]);

            alpha += part >> 24;
            grey += grey_of(part);
        }
        /* Cairo wants a pixel's colour already scaled by how opaque it is,
         * as the sum is: the rays that met nothing added nothing. */
        out[column] = (guint32)((alpha + EDGE_RAYS / 2) / EDGE_RAYS) << 24 |
                      0x010101u * (guint32)((grey + EDGE_RAYS / 2) / EDGE_RAYS);
    }
}

static void draw_rows(Picture *picture)
{
    for (;;) {
        const int from = g_atomic_int_add(&picture->next_row, ROWS_AT_A_TIME);

        if (from >= picture->height)
            return;
        for (int row = from; row < MIN(from + ROWS_AT_A_TIME, picture->height); row++)
            draw_row(picture, row);
    }
}

static void draw_rows_in_thread(gpointer data, gpointer unused)
{
    Picture *picture = data;

    draw_rows(picture);
    g_mutex_lock(&picture->lock);
    picture->threads_at_work--;
    g_cond_signal(&picture->thread_done);
    g_mutex_unlock(&picture->lock);
}

/* Draws every row of the picture, on all the threads there are. */
static void draw_all_rows(Picture *picture)
{
    GThreadPool *threads = picture->solid->threads;
    /* A thread is not worth waking for a few rows. */
    const int others = threads == NULL ? 0 : MIN(g_thread_pool_get_max_threads(threads),
                                                 picture->height / (4 * ROWS_AT_A_TIME));

    g_atomic_int_set(&picture->next_row, 0);
    picture->threads_at_work = 0;
    for (int thread = 0; thread < others; thread++)
        if (g_thread_pool_push(threads, picture, NULL))
            picture->threads_at_work++;
    draw_rows(picture);
    g_mutex_lock(&picture->lock);
    while (picture->threads_at_work > 0)
        g_cond_wait(&picture->thread_done, &picture->lock);
    g_mutex_unlock(&picture->lock);
}

void solid_render(const Solid *solid, const Turn *turn, const guint8 lut[256], double scale, gboolean smooth_edges,
                  guint32 *pixels, int stride, int width, int height)
{
    const Volume *vol = solid->vol;
    const int voxels[3] = { vol->nx, vol->ny, vol->nz };
    /* The middle of the picture's first pixel, from the picture's middle. */
    const double left = (0.5 - width / 2.0) / scale, top = (height / 2.0 - 0.5) / scale;
    double light[3] = { LIGHT_RIGHT, LIGHT_UP, LIGHT_OUT };
    double fastest = 0, length = 0;
    Picture picture = { .solid = solid, .lut = lut, .pixels = pixels, .stride = stride, .width = width,
                        .height = height };
    guint32 *rough;

    for (int row = 0; row < height; row++)
        memset((guint8 *)pixels + (gsize)row * stride, 0, width * sizeof(guint32));
    /* Nothing in the volume is solid. */
    if (solid->low[0] > solid->high[0])
        return;

    normalise(light);
    for (int axis = 0; axis < 3; axis++) {
        const double spacing = vol->spacing[axis];

        picture.across[axis] = turn->right[axis] / scale / spacing;
        picture.down[axis] = -turn->up[axis] / scale / spacing;
        picture.along[axis] = -turn->out[axis] / spacing;
        picture.start[axis] =
            voxels[axis] / 2.0 - 0.5 + (left * turn->right[axis] + top * turn->up[axis]) / spacing;
        picture.light[axis] = light[0] * turn->right[axis] + light[1] * turn->up[axis] + light[2] * turn->out[axis];
        fastest = MAX(fastest, fabs(picture.along[axis]));
        length += picture.along[axis] * picture.along[axis];
    }
    picture.skip = 1 / fastest;
    picture.step = RAY_STEP / sqrt(length);

    g_mutex_init(&picture.lock);
    g_cond_init(&picture.thread_done);
    draw_all_rows(&picture);
    if (smooth_edges) {
        rough = g_new(guint32, (gsize)width * height);
        for (int row = 0; row < height; row++)
            memcpy(rough + (gsize)row * width, (guint8 *)pixels + (gsize)row * stride, width * sizeof(guint32));
        picture.rough = rough;
        draw_all_rows(&picture);
        g_free(rough);
    }
    g_mutex_clear(&picture.lock);
    g_cond_clear(&picture.thread_done);
}
