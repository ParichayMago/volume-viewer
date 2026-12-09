#include <glib.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "solid.h"
#include "volume.h"

#define BACKGROUND 12
#define BOX 108
#define SPHERE 200
/* How many voxels the sphere has in the slice through its middle. */
#define SPHERE_SECTION 197

/* The darkest that shading makes each shape, with every voxel value shown as
 * itself, and the brightest that the light makes it. */
#define BOX_DARKEST (BACKGROUND + (int)((BOX - BACKGROUND) * SOLID_SHADE))
#define SPHERE_DARKEST (BACKGROUND + (int)((SPHERE - BACKGROUND) * SOLID_SHADE))
#define BOX_BRIGHTEST (BACKGROUND + (int)((BOX - BACKGROUND) * (SOLID_SHADE + SOLID_LIGHT) + 0.5))
#define SPHERE_BRIGHTEST (BACKGROUND + (int)((SPHERE - BACKGROUND) * (SOLID_SHADE + SOLID_LIGHT) + 0.5))

/* Which way the light is from the middle of a picture: to the left and up,
 * and less far off than towards the viewer. */
#define LIGHT_LEFT 0.17
#define LIGHT_UP 0.39

/* The volume seen from in front, as in a coronal slice: x across, z up, and
 * the first coronal slice nearest. */
static const Turn front = { { 1, 0, 0 }, { 0, 0, 1 }, { 0, -1, 0 } };

static double dot(const double a[3], const double b[3])
{
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

static void expect_direction(const double got[3], double x, double y, double z)
{
    g_assert_cmpfloat_with_epsilon(got[0], x, 1e-9);
    g_assert_cmpfloat_with_epsilon(got[1], y, 1e-9);
    g_assert_cmpfloat_with_epsilon(got[2], z, 1e-9);
}

/* The three directions of a turn are each one long and square to each other,
 * and the volume is not mirrored. */
static void expect_square(const Turn *turn)
{
    const double cross[3] = { turn->right[1] * turn->up[2] - turn->right[2] * turn->up[1],
                              turn->right[2] * turn->up[0] - turn->right[0] * turn->up[2],
                              turn->right[0] * turn->up[1] - turn->right[1] * turn->up[0] };

    g_assert_cmpfloat_with_epsilon(dot(turn->right, turn->right), 1, 1e-9);
    g_assert_cmpfloat_with_epsilon(dot(turn->up, turn->up), 1, 1e-9);
    g_assert_cmpfloat_with_epsilon(dot(turn->right, turn->up), 0, 1e-9);
    expect_direction(turn->out, cross[0], cross[1], cross[2]);
}

/* A volume of the given size and spacing with every voxel `value`. */
static Volume *filled_volume(int nx, int ny, int nz, double spacing_z, guint8 value)
{
    Volume *vol = g_new0(Volume, 1);

    vol->nx = nx;
    vol->ny = ny;
    vol->nz = nz;
    vol->spacing[0] = vol->spacing[1] = 1.0;
    vol->spacing[2] = spacing_z;
    vol->data = g_malloc((gsize)nx * ny * nz);
    memset(vol->data, value, (gsize)nx * ny * nz);
    vol->min = vol->max = value;
    return vol;
}

/* A square picture of a volume, `size` pixels each way, with every voxel
 * value shown as itself. */
typedef struct {
    int size;
    guint32 *pixels;
} Picture;

static Picture *picture_new(const Volume *vol, const Turn *turn, double scale, int size, gboolean smooth_edges)
{
    Picture *picture = g_new0(Picture, 1);
    Solid *solid = solid_new(vol);
    guint8 lut[256];

    for (int v = 0; v < 256; v++)
        lut[v] = v;
    picture->size = size;
    picture->pixels = g_new(guint32, size * size);
    /* Whatever was there before must not show through. */
    memset(picture->pixels, 0x5A, size * size * sizeof(guint32));
    solid_render(solid, turn, lut, scale, smooth_edges, picture->pixels, size * sizeof(guint32), size, size);
    solid_free(solid);
    return picture;
}

static void picture_free(Picture *picture)
{
    g_free(picture->pixels);
    g_free(picture);
}

static guint32 pixel_at(const Picture *picture, int x, int y)
{
    return picture->pixels[x + picture->size * y];
}

/* What a pixel of a picture of the phantom drawn without smoothed edges
 * shows. Any other pixel fails the test: the box is never as bright as the
 * sphere's darkest part, nor the sphere as dark as the box's brightest. */
typedef enum { NOTHING, OF_BOX, OF_SPHERE } Shown;

static Shown shown_at(const Picture *picture, int x, int y)
{
    const guint32 pixel = pixel_at(picture, x, y);
    const int grey = pixel & 0xFF;

    if (pixel == 0)
        return NOTHING;
    g_assert_cmphex(pixel, ==, 0xFF000000u | 0x010101u * grey);
    if (grey <= BOX_BRIGHTEST) {
        g_assert_cmpint(grey, >=, BOX_DARKEST);
        return OF_BOX;
    }
    g_assert_cmpint(grey, >=, SPHERE_DARKEST);
    g_assert_cmpint(grey, <=, SPHERE_BRIGHTEST);
    return OF_SPHERE;
}

/* How many pixels of a picture of the phantom show each shape, and where the
 * middle of each shape's pixels is. */
typedef struct {
    int pixels[OF_SPHERE + 1];
    double x[OF_SPHERE + 1], y[OF_SPHERE + 1];
} Count;

static Count count_shapes(const Picture *picture)
{
    Count count = { 0 };

    for (int y = 0; y < picture->size; y++) {
        for (int x = 0; x < picture->size; x++) {
            const Shown shown = shown_at(picture, x, y);

            count.pixels[shown]++;
            count.x[shown] += x;
            count.y[shown] += y;
        }
    }
    for (int shown = 0; shown <= OF_SPHERE; shown++) {
        count.x[shown] /= MAX(count.pixels[shown], 1);
        count.y[shown] /= MAX(count.pixels[shown], 1);
    }
    return count;
}

/* The view opens on the volume seen from in front, a little from the right
 * and from above. */
static void test_opening_turn_shows_three_sides(void)
{
    Turn turn;

    turn_reset(&turn);
    expect_square(&turn);
    /* x runs mostly to the right and z mostly up, as in a coronal slice. */
    g_assert_cmpfloat(turn.right[0], >, 0.9);
    g_assert_cmpfloat(turn.up[2], >, 0.8);
    /* The side of the first coronal slice, the side of the last voxels
     * along x and the side of the last axial slice face the viewer, each at
     * an angle of its own. */
    g_assert_cmpfloat(-turn.out[1], >, 0.7);
    g_assert_cmpfloat(turn.out[0], >, 0.2);
    g_assert_cmpfloat(turn.out[2], >, 0.2);
    g_assert_cmpfloat(turn.out[2] - turn.out[0], >, 0.15);
    g_assert_cmpfloat(-turn.out[1] - turn.out[2], >, 0.15);
}

/* The near side of the volume goes the way the drag does. */
static void test_drag_turns_the_near_side_with_the_pointer(void)
{
    Turn turn = front;

    /* A quarter turn to the right brings the near side to the right and the
     * left side to the front. */
    turn_drag(&turn, G_PI / 2, 0);
    expect_direction(turn.right, 0, -1, 0);
    expect_direction(turn.up, 0, 0, 1);
    expect_direction(turn.out, -1, 0, 0);

    /* A quarter turn down takes the near side under and brings the top to
     * the front. */
    turn = front;
    turn_drag(&turn, 0, G_PI / 2);
    expect_direction(turn.right, 1, 0, 0);
    expect_direction(turn.up, 0, 1, 0);
    expect_direction(turn.out, 0, 0, 1);

    /* A drag across comes before one down. */
    turn = front;
    turn_drag(&turn, G_PI / 2, G_PI / 2);
    expect_direction(turn.right, 0, -1, 0);
    expect_direction(turn.up, 1, 0, 0);
    expect_direction(turn.out, 0, 0, 1);
}

static void test_drags_add_up_and_stay_square(void)
{
    Turn turn, opening;

    turn_reset(&opening);

    /* Dragging back undoes a drag. */
    turn = opening;
    turn_drag(&turn, 0.7, 0);
    turn_drag(&turn, 0, -0.4);
    turn_drag(&turn, 0, 0.4);
    turn_drag(&turn, -0.7, 0);
    expect_direction(turn.right, opening.right[0], opening.right[1], opening.right[2]);
    expect_direction(turn.out, opening.out[0], opening.out[1], opening.out[2]);

    /* A whole turn in many small drags ends where it began. */
    turn = opening;
    for (int step = 0; step < 3600; step++)
        turn_drag(&turn, 2 * G_PI / 3600, 0);
    expect_direction(turn.right, opening.right[0], opening.right[1], opening.right[2]);
    expect_direction(turn.up, opening.up[0], opening.up[1], opening.up[2]);

    /* However the volume has been dragged about, it is only turned. */
    for (int step = 0; step < 5000; step++)
        turn_drag(&turn, 0.31 * sin(step), 0.17 * cos(3 * step));
    expect_square(&turn);
}

static void test_projects_places_in_the_volume(void)
{
    Volume *vol = filled_volume(40, 20, 10, 3.0, 0);
    const double first[3] = { 0, 0, 0 }, middle[3] = { 20, 10, 5 }, last[3] = { 40, 20, 10 };
    Turn turn = front;
    double across, down, depth;

    /* From in front the first corner is at the bottom left and nearest. */
    turn_project(&turn, vol, first, &across, &down, &depth);
    g_assert_cmpfloat_with_epsilon(across, -20, 1e-9);
    g_assert_cmpfloat_with_epsilon(down, 15, 1e-9);
    g_assert_cmpfloat_with_epsilon(depth, 10, 1e-9);
    turn_project(&turn, vol, last, &across, &down, &depth);
    g_assert_cmpfloat_with_epsilon(across, 20, 1e-9);
    g_assert_cmpfloat_with_epsilon(down, -15, 1e-9);
    g_assert_cmpfloat_with_epsilon(depth, -10, 1e-9);

    /* The volume turns about its middle, inside a ball that holds it. */
    turn_drag(&turn, 1.1, -0.6);
    turn_project(&turn, vol, middle, &across, &down, &depth);
    g_assert_cmpfloat_with_epsilon(across, 0, 1e-9);
    g_assert_cmpfloat_with_epsilon(down, 0, 1e-9);
    g_assert_cmpfloat_with_epsilon(depth, 0, 1e-9);
    turn_project(&turn, vol, last, &across, &down, &depth);
    g_assert_cmpfloat_with_epsilon(sqrt(across * across + down * down + depth * depth),
                                   solid_diameter(vol) / 2, 1e-9);
    g_assert_cmpfloat_with_epsilon(solid_diameter(vol), sqrt(40 * 40 + 20 * 20 + 30 * 30), 1e-9);
    volume_free(vol);
}

/* The picture the view opens with shows the sphere and the box whole and
 * apart, the sphere on the left as in the slices. */
static void test_opening_picture_shows_both_shapes_apart(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int size = 480;
    const double scale = size / solid_diameter(vol);
    Picture *picture;
    Count count;
    Turn turn;

    g_assert_nonnull(vol);
    turn_reset(&turn);
    picture = picture_new(vol, &turn, scale, size, FALSE);
    count = count_shapes(picture);

    /* The sphere's widest section is 197 voxels, and its surface lies a
     * little outside its voxels' middles. The box is 7 x 13 x 7 voxels and
     * shows three of its sides, so more than the largest one. */
    g_assert_cmpfloat(count.pixels[OF_SPHERE], >, SPHERE_SECTION * scale * scale);
    g_assert_cmpfloat(count.pixels[OF_SPHERE], <, 1.15 * SPHERE_SECTION * scale * scale);
    g_assert_cmpfloat(count.pixels[OF_BOX], >, 7 * 13 * scale * scale);
    g_assert_cmpfloat(count.pixels[OF_BOX], <, 2 * 7 * 13 * scale * scale);
    g_assert_cmpfloat(count.x[OF_SPHERE], <, size / 2);
    g_assert_cmpfloat(count.x[OF_BOX], >, size / 2);

    /* Black lies between them all the way: no pixel of one is next to a
     * pixel of the other. */
    for (int y = 0; y < size - 1; y++) {
        for (int x = 0; x < size - 1; x++) {
            const Shown here = shown_at(picture, x, y);

            if (here == NOTHING)
                continue;
            for (int beside = 0; beside < 2; beside++) {
                const Shown there = shown_at(picture, x + !beside, y + beside);

                g_assert_true(there == NOTHING || there == here);
            }
        }
    }
    picture_free(picture);
    volume_free(vol);
}

/* From whichever side the volume is seen, every pixel of the box is darker
 * than every pixel of the sphere, and neither is as dark as the background:
 * count_shapes fails for any pixel that is not. The sphere is in sight from
 * every side, and the box from all but the sphere's, where the sphere is in
 * front of it. */
static void test_shapes_keep_their_greys_from_every_side(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int size = 200;
    int with_box = 0, turns = 0;

    g_assert_nonnull(vol);
    for (int across = 0; across < 360; across += 30) {
        for (int down = -90; down <= 90; down += 30) {
            Turn turn = front;
            Picture *picture;
            Count count;

            turn_drag(&turn, across * G_PI / 180, down * G_PI / 180);
            picture = picture_new(vol, &turn, size / solid_diameter(vol), size, FALSE);
            count = count_shapes(picture);
            g_assert_cmpint(count.pixels[OF_SPHERE], >, 1000);
            /* The sphere is at the low end of x, the box at the high end. */
            if (count.pixels[OF_BOX] > 300)
                with_box++;
            else
                g_assert_cmpfloat(turn.out[0], <, -0.8);
            turns++;
            picture_free(picture);
        }
    }
    g_assert_cmpint(with_box, >=, turns - 4);
    volume_free(vol);
}

/* The shaded greys stay apart at every brightness and contrast: even a side
 * of the box that faces right away from the light is off the black of the
 * background, and the sphere's darkest part is brighter than any of the
 * box. */
static void test_shaded_shapes_stay_distinct_at_every_tone_setting(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    int box_off_black = 255, sphere_off_box = 255;

    g_assert_nonnull(vol);
    for (int brightness = -TONE_MAX; brightness <= TONE_MAX; brightness++) {
        for (int contrast = -TONE_MAX; contrast <= TONE_MAX; contrast++) {
            guint8 lut[256];

            volume_tone_lut(vol, brightness, contrast, lut);
            box_off_black = MIN(box_off_black, lut[BOX_DARKEST] - lut[BACKGROUND]);
            sphere_off_box = MIN(sphere_off_box, lut[SPHERE_DARKEST] - lut[BOX]);
        }
    }
    g_test_message("darkest box %d off black, darkest sphere %d off the box", box_off_black, sphere_off_box);
    g_assert_cmpint(box_off_black, >=, 16);
    g_assert_cmpint(sphere_off_box, >=, 1);
    volume_free(vol);
}

/* The box's first and last corners, counted in voxels from the volume's
 * first corner. */
static const double box_low[3] = { 25, 13, 17 }, box_high[3] = { 32, 26, 24 };

/* The grey that a picture of the phantom, drawn `scale` pixels to a
 * millimetre, has at a place in the volume, or -1 where it does not show the
 * box there. */
static int box_grey_at(const Picture *picture, const Volume *vol, const Turn *turn, double scale,
                       const double place[3])
{
    double across, down, depth;
    int x, y;

    turn_project(turn, vol, place, &across, &down, &depth);
    x = (int)floor(picture->size / 2.0 + across * scale);
    y = (int)floor(picture->size / 2.0 + down * scale);
    if (x < 0 || x >= picture->size || y < 0 || y >= picture->size || shown_at(picture, x, y) != OF_BOX)
        return -1;
    return pixel_at(picture, x, y) & 0xFF;
}

/* A shape is shaded by the way its surface faces, so in the picture the view
 * opens with the box's three sides differ, and the sphere is brightest
 * towards the light and darker away from it. */
static void test_shading_shows_the_shapes_form(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int size = 480;
    Picture *picture;
    Count count;
    Turn turn;
    int x, y, towards_rim, lit, shaded, sides[3];

    g_assert_nonnull(vol);
    turn_reset(&turn);
    picture = picture_new(vol, &turn, size / solid_diameter(vol), size, FALSE);
    count = count_shapes(picture);

    /* The three sides of the box that are in sight, read in the middle of
     * each, are three greys: its top the brightest, and its right side, which
     * faces away from the light, far the darkest. */
    for (int axis = 0; axis < 3; axis++) {
        double middle[3];

        for (int other = 0; other < 3; other++)
            middle[other] = (box_low[other] + box_high[other]) / 2;
        middle[axis] = turn.out[axis] > 0 ? box_high[axis] - 0.5 : box_low[axis] + 0.5;
        sides[axis] = box_grey_at(picture, vol, &turn, size / solid_diameter(vol), middle);
    }
    g_test_message("the box's sides across x, y and z are %d, %d and %d", sides[0], sides[1], sides[2]);
    g_assert_cmpint(sides[0], >=, BOX_DARKEST);
    g_assert_cmpint(sides[1] - sides[0], >=, 18);
    g_assert_cmpint(sides[2] - sides[1], >=, 5);

    /* Most of the way from the sphere's middle to its rim, the side the
     * light is on is far brighter than the side away from it. */
    x = (int)count.x[OF_SPHERE];
    y = (int)count.y[OF_SPHERE];
    towards_rim = (int)(0.6 * sqrt(count.pixels[OF_SPHERE] / G_PI));
    lit = pixel_at(picture, x - towards_rim, y - towards_rim) & 0xFF;
    shaded = pixel_at(picture, x + towards_rim, y + towards_rim) & 0xFF;
    g_test_message("the sphere is %d towards the light and %d away from it", lit, shaded);
    g_assert_cmpint(lit - shaded, >=, 40);
    picture_free(picture);
    volume_free(vol);
}

/* The light stays where it is while the volume turns: from whichever side
 * the sphere is seen, its brightest part is the same way from its middle, up
 * and to the left, where the light is, and is as bright each time. The light
 * is dim, and nothing is as bright as its voxels are in the slices. */
static void test_light_stays_put_while_the_volume_turns(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    /* Drags that bring each side of the volume to the front in turn: the
     * four round its upright axis, then its top and its bottom. */
    static const double drags[6][2] = { { 0, 0 },        { G_PI / 2, 0 }, { G_PI, 0 },
                                        { -G_PI / 2, 0 }, { 0, G_PI / 2 }, { 0, -G_PI / 2 } };
    const int size = 240, scale = 5;
    int seen = 0;

    g_assert_nonnull(vol);
    for (int side = 0; side < 6; side++) {
        Turn turn = front;
        Picture *picture;
        Count count;
        double radius, left = 0, up = 0;
        int brightest = 0, bright = 0;

        turn_drag(&turn, drags[side][0], drags[side][1]);
        picture = picture_new(vol, &turn, scale, size, FALSE);
        count = count_shapes(picture);
        radius = sqrt(count.pixels[OF_SPHERE] / G_PI);
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                const int grey = pixel_at(picture, x, y) & 0xFF;

                if (shown_at(picture, x, y) != OF_SPHERE)
                    continue;
                brightest = MAX(brightest, grey);
                if (grey < SPHERE_BRIGHTEST - 2)
                    continue;
                bright++;
                left += count.x[OF_SPHERE] - x;
                up += count.y[OF_SPHERE] - y;
            }
        }
        picture_free(picture);
        /* From the box's side the box is in front of the sphere. */
        if (turn.out[0] > 0.9)
            continue;
        seen++;
        g_test_message("side %d: the sphere is brightest, %d, %.2f of the way to its rim to the left and %.2f up",
                       side, brightest, left / bright / radius, up / bright / radius);
        g_assert_cmpint(brightest, ==, SPHERE_BRIGHTEST);
        g_assert_cmpint(brightest, <, SPHERE);
        g_assert_cmpint(bright, >, 20);
        g_assert_cmpfloat_with_epsilon(left / bright / radius, LIGHT_LEFT, 0.1);
        g_assert_cmpfloat_with_epsilon(up / bright / radius, LIGHT_UP, 0.1);
    }
    g_assert_cmpint(seen, ==, 5);
    volume_free(vol);
}

/* However the volume is turned, the box does not flatten into a patch of one
 * grey, and no two of its sides run into each other. Wherever two of its
 * sides are well in sight, the two are apart at the corner where they meet:
 * either their middles differ in grey, or the edge between them stands out
 * from both. And whenever the sphere is in front of none of the sides in
 * sight, the box has a pair of sides that are well apart. */
static void test_box_never_flattens_however_it_is_turned(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const double *low = box_low, *high = box_high;
    const int size = 280;
    const double scale = size / solid_diameter(vol);
    int turns = 0, least = 255, corners = 0, least_at_a_corner = 255;
    double sum = 0;

    g_assert_nonnull(vol);
    for (int across = 0; across < 360; across += 10) {
        for (int down = -80; down <= 80; down += 20) {
            /* Every other turn has the volume tipped sideways as well. */
            for (int tipped = 0; tipped < 2; tipped++) {
                Turn turn = front;
                Picture *picture;
                int contrast = -1;
                gboolean hidden = FALSE;

                turn_drag(&turn, across * G_PI / 180, down * G_PI / 180);
                if (tipped)
                    turn_drag(&turn, 1.0, 0.6);
                picture = picture_new(vol, &turn, scale, size, FALSE);
                for (int a = 0; a < 3; a++) {
                    for (int b = a + 1; b < 3; b++) {
                        const int c = 3 - a - b;
                        /* The sides across `a` and `b` that face the viewer,
                         * and how far in from them the surface lies. */
                        const gboolean far_a = turn.out[a] > 0, far_b = turn.out[b] > 0;
                        const double in_a = far_a ? -0.5 : 0.5, in_b = far_b ? -0.5 : 0.5;
                        double side_a[3], side_b[3], edge[3];
                        int grey_a, grey_b, grey_edge, apart;

                        if (fabs(turn.out[a]) < 0.3 || fabs(turn.out[b]) < 0.3)
                            continue;
                        side_a[c] = side_b[c] = edge[c] = (low[c] + high[c]) / 2;
                        side_a[a] = edge[a] = (far_a ? high[a] : low[a]) + in_a;
                        side_b[b] = edge[b] = (far_b ? high[b] : low[b]) + in_b;
                        side_a[b] = (low[b] + high[b]) / 2;
                        side_b[a] = (low[a] + high[a]) / 2;
                        grey_a = box_grey_at(picture, vol, &turn, scale, side_a);
                        grey_b = box_grey_at(picture, vol, &turn, scale, side_b);
                        grey_edge = box_grey_at(picture, vol, &turn, scale, edge);
                        if (grey_a < 0 || grey_b < 0 || grey_edge < 0) {
                            hidden = TRUE;
                            continue;
                        }
                        apart = MAX(abs(grey_a - grey_b), MAX(abs(grey_edge - grey_a), abs(grey_edge - grey_b)));
                        if (apart < 4)
                            g_test_message("turned %d across and %d down%s: sides %d and %d, the edge between %d",
                                           across, down, tipped ? ", tipped" : "", grey_a, grey_b, grey_edge);
                        corners++;
                        least_at_a_corner = MIN(least_at_a_corner, apart);
                        contrast = MAX(contrast, apart);
                    }
                }
                picture_free(picture);
                if (hidden || contrast < 0)
                    continue;
                if (contrast < 7)
                    g_test_message("turned %d across and %d down%s: no more than %d greys between the box's sides",
                                   across, down, tipped ? ", tipped" : "", contrast);
                turns++;
                sum += contrast;
                least = MIN(least, contrast);
            }
        }
    }
    g_test_message("%d turns with the box's sides in sight: at least %d greys between them, %.1f on average", turns,
                   least, sum / turns);
    g_test_message("%d corners between two sides in sight: at least %d greys apart", corners, least_at_a_corner);
    g_assert_cmpint(turns, >, 300);
    g_assert_cmpint(least, >=, 7);
    g_assert_cmpint(corners, >, 500);
    g_assert_cmpint(least_at_a_corner, >=, 3);
    volume_free(vol);
}

/* Seen from the side the sphere is on, the sphere is whole and hides all but
 * a sliver of the box. Seen from the other side the box is whole, in front of
 * the sphere. */
static void test_nearer_shape_hides_the_farther(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int size = 400, scale = 8;
    const double side = 13 * 7 * scale * scale, disc = SPHERE_SECTION * scale * scale;
    Turn turn = front;
    Picture *picture;
    Count count;

    g_assert_nonnull(vol);
    turn_drag(&turn, G_PI / 2, 0);
    picture = picture_new(vol, &turn, scale, size, FALSE);
    count = count_shapes(picture);
    g_assert_cmpfloat(count.pixels[OF_SPHERE], >, disc);
    g_assert_cmpfloat(count.pixels[OF_SPHERE], <, 1.15 * disc);
    g_assert_cmpfloat(count.pixels[OF_BOX], <, 0.05 * side);
    picture_free(picture);

    turn = front;
    turn_drag(&turn, -G_PI / 2, 0);
    picture = picture_new(vol, &turn, scale, size, FALSE);
    count = count_shapes(picture);
    g_assert_cmpfloat(count.pixels[OF_BOX], >, 0.95 * side);
    g_assert_cmpfloat(count.pixels[OF_BOX], <, 1.1 * side);
    g_assert_cmpfloat(count.pixels[OF_SPHERE], <, 1.15 * disc - 0.9 * side);
    g_assert_cmpfloat(count.pixels[OF_SPHERE], >, disc - 1.1 * side);
    picture_free(picture);
    volume_free(vol);
}

/* Seen from in front, the picture is the coronal slices one behind the
 * other: through the middle of every voxel of a coronal slice, it shows the
 * shape that the first coronal slice with a shape there has. */
static void test_front_view_is_the_coronal_slices_in_a_row(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int scale = 9;
    Picture *picture;
    int of_box = 0, of_sphere = 0;

    g_assert_nonnull(vol);
    picture = picture_new(vol, &front, scale, 40 * scale, FALSE);
    for (int z = 0; z < 40; z++) {
        for (int x = 0; x < 40; x++) {
            /* A coronal slice has the last axial slice in its top row. */
            const Shown shown = shown_at(picture, x * scale + scale / 2, (39 - z) * scale + scale / 2);
            Shown expected = NOTHING;

            for (int y = 0; y < 40 && expected == NOTHING; y++)
                expected = volume_at(vol, x, y, z) == SPHERE ? OF_SPHERE
                           : volume_at(vol, x, y, z) == BOX  ? OF_BOX
                                                             : NOTHING;
            g_assert_cmpint(shown, ==, expected);
            of_box += shown == OF_BOX;
            of_sphere += shown == OF_SPHERE;
        }
    }
    g_assert_cmpint(of_box, ==, 7 * 7);
    g_assert_cmpint(of_sphere, ==, SPHERE_SECTION);
    picture_free(picture);
    volume_free(vol);
}

/* A shape that reaches the side of the volume ends there in a flat face,
 * which is all one grey; it is not seen into. */
static void test_shape_cut_by_the_volumes_side_is_closed(void)
{
    Volume *vol = filled_volume(8, 8, 8, 1.0, 0);
    const int scale = 10, size = 120;
    int opaque, greys[2];

    /* The half of the volume with the higher x is solid. */
    for (int z = 0; z < 8; z++)
        for (int y = 0; y < 8; y++)
            for (int x = 4; x < 8; x++)
                vol->data[x + 8 * (y + 8 * z)] = 200;
    vol->max = 200;

    /* From the side of the highest x and from the side of the lowest, the
     * solid half fills the volume's whole side. */
    for (int from_low = 0; from_low < 2; from_low++) {
        Turn turn = front;
        Picture *picture;

        turn_drag(&turn, from_low ? G_PI / 2 : -G_PI / 2, 0);
        picture = picture_new(vol, &turn, scale, size, FALSE);
        opaque = 0;
        greys[from_low] = pixel_at(picture, size / 2, size / 2) & 0xFF;
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                const gboolean inside = x >= 20 && x < 100 && y >= 20 && y < 100;

                g_assert_cmphex(pixel_at(picture, x, y), ==,
                                inside ? 0xFF000000u | 0x010101u * greys[from_low] : 0);
                opaque += inside;
            }
        }
        g_assert_cmpint(opaque, ==, 80 * 80);
        picture_free(picture);
    }
    /* Both faces are turned the same way to the light. */
    g_assert_cmpint(greys[0], ==, greys[1]);
    g_assert_cmpint(greys[0], >, 200 * SOLID_SHADE);
    g_assert_cmpint(greys[0], <, 200 * (SOLID_SHADE + SOLID_LIGHT));
    volume_free(vol);
}

/* Voxels that are further apart along z are as much taller in the picture:
 * 10 x 10 x 5 voxels twice as far apart along z are a cube. */
static void test_voxels_further_apart_are_drawn_longer(void)
{
    Volume *vol = filled_volume(14, 14, 9, 2.0, 0);
    const int scale = 6, size = 240;
    Picture *picture;
    int left = size, right = -1, top = size, bottom = -1;

    for (int z = 2; z < 7; z++)
        for (int y = 2; y < 12; y++)
            for (int x = 2; x < 12; x++)
                vol->data[x + 14 * (y + 14 * z)] = 255;
    vol->max = 255;

    picture = picture_new(vol, &front, scale, size, FALSE);
    for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
            if (pixel_at(picture, x, y) == 0)
                continue;
            left = MIN(left, x);
            right = MAX(right, x);
            top = MIN(top, y);
            bottom = MAX(bottom, y);
        }
    }
    /* 10 voxels across are 10 mm, and 5 voxels up are 10 mm as well. The
     * surface lies up to half a voxel outside the solid voxels, which along
     * z is twice as far. */
    g_assert_cmpint(right - left + 1, >=, 10 * scale);
    g_assert_cmpint(right - left + 1, <=, 11 * scale);
    g_assert_cmpint(bottom - top + 1, >=, 10 * scale);
    g_assert_cmpint(bottom - top + 1, <=, 12 * scale);
    g_assert_cmpint(left + right, ==, size - 1);
    g_assert_cmpint(top + bottom, ==, size - 1);
    picture_free(picture);
    volume_free(vol);
}

static void expect_empty(const Volume *vol)
{
    Turn turn;
    Picture *picture;

    turn_reset(&turn);
    picture = picture_new(vol, &turn, 4, 64, TRUE);
    for (int i = 0; i < 64 * 64; i++)
        g_assert_cmphex(picture->pixels[i], ==, 0);
    picture_free(picture);
}

/* A volume with nothing in it, or of a single slice, row or voxel, is drawn
 * as well as any. */
static void test_draws_volumes_with_nothing_solid_and_flat_ones(void)
{
    Volume *even = filled_volume(6, 5, 4, 1.0, 77);
    Volume *voxel = filled_volume(1, 1, 1, 1.0, 9);
    Volume *slice = filled_volume(9, 9, 1, 1.0, 0);
    Volume *row = filled_volume(9, 1, 1, 1.0, 0);
    Picture *picture;
    int opaque = 0;

    expect_empty(even);
    expect_empty(voxel);
    expect_empty(row);

    /* A single slice with a bright square in it shows the square. */
    for (int y = 3; y < 6; y++)
        for (int x = 3; x < 6; x++)
            slice->data[x + 9 * y] = 255;
    slice->max = 255;
    row->data[4] = 255;
    row->max = 255;

    picture = picture_new(row, &front, 8, 96, TRUE);
    for (int i = 0; i < 96 * 96; i++)
        opaque += picture->pixels[i] >> 24 == 0xFF;
    g_assert_cmpint(opaque, >, 30);
    g_assert_cmpint(opaque, <, 2 * 8 * 8);
    picture_free(picture);

    /* From above, the square is seen flat on. */
    opaque = 0;
    {
        Turn turn = front;

        turn_drag(&turn, 0, G_PI / 2);
        picture = picture_new(slice, &turn, 8, 96, FALSE);
    }
    for (int i = 0; i < 96 * 96; i++)
        opaque += picture->pixels[i] != 0;
    g_assert_cmpint(opaque, >=, 3 * 3 * 8 * 8);
    g_assert_cmpint(opaque, <=, 4 * 4 * 8 * 8);
    picture_free(picture);

    volume_free(even);
    volume_free(voxel);
    volume_free(slice);
    volume_free(row);
}

/* Smoothing changes only the pixels that an edge runs through. Around a
 * shape those are partly transparent, with their grey scaled to match. */
static void test_smooth_edges_blend_only_the_edges(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    const int size = 300;
    Picture *plain, *smooth;
    Turn turn;
    int changed = 0, partial = 0, opaque = 0;

    g_assert_nonnull(vol);
    turn_reset(&turn);
    plain = picture_new(vol, &turn, size / solid_diameter(vol), size, FALSE);
    smooth = picture_new(vol, &turn, size / solid_diameter(vol), size, TRUE);
    for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
            const guint32 before = pixel_at(plain, x, y), after = pixel_at(smooth, x, y);
            const int alpha = after >> 24, grey = after & 0xFF;

            g_assert_cmphex(after & 0xFFFFFF, ==, 0x010101u * grey);
            g_assert_cmpint(grey, <=, alpha);
            opaque += alpha == 255;
            partial += alpha > 0 && alpha < 255;
            if (after == before)
                continue;
            changed++;
            /* A pixel off the picture's rim that changed has a pixel next
             * to it that showed something else. */
            g_assert_true(x > 0 && x < size - 1 && y > 0 && y < size - 1);
            g_assert_true(before != pixel_at(plain, x - 1, y) || before != pixel_at(plain, x + 1, y) ||
                          before != pixel_at(plain, x, y - 1) || before != pixel_at(plain, x, y + 1));
        }
    }
    g_test_message("%d pixels changed, %d partly transparent, %d opaque", changed, partial, opaque);
    g_assert_cmpint(partial, >, 200);
    g_assert_cmpint(partial, <, opaque / 8);
    g_assert_cmpint(changed, >=, partial);
    picture_free(plain);
    picture_free(smooth);
    volume_free(vol);
}

/* The picture is drawn by several threads at once, and comes out the same
 * each time. */
static void test_picture_is_the_same_every_time(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    Picture *first;
    Turn turn;

    g_assert_nonnull(vol);
    turn_reset(&turn);
    turn_drag(&turn, 0.4, 0.3);
    first = picture_new(vol, &turn, 5, 333, TRUE);
    for (int again = 0; again < 5; again++) {
        Picture *next = picture_new(vol, &turn, 5, 333, TRUE);

        g_assert_cmpmem(first->pixels, 333 * 333 * sizeof(guint32), next->pixels, 333 * 333 * sizeof(guint32));
        picture_free(next);
    }
    picture_free(first);
    volume_free(vol);
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/solid/opening-turn-shows-three-sides", test_opening_turn_shows_three_sides);
    g_test_add_func("/solid/drag-turns-the-near-side-with-the-pointer",
                    test_drag_turns_the_near_side_with_the_pointer);
    g_test_add_func("/solid/drags-add-up-and-stay-square", test_drags_add_up_and_stay_square);
    g_test_add_func("/solid/projects-places-in-the-volume", test_projects_places_in_the_volume);
    g_test_add_func("/solid/opening-picture-shows-both-shapes-apart",
                    test_opening_picture_shows_both_shapes_apart);
    g_test_add_func("/solid/shapes-keep-their-greys-from-every-side",
                    test_shapes_keep_their_greys_from_every_side);
    g_test_add_func("/solid/shaded-shapes-stay-distinct-at-every-tone-setting",
                    test_shaded_shapes_stay_distinct_at_every_tone_setting);
    g_test_add_func("/solid/shading-shows-the-shapes-form", test_shading_shows_the_shapes_form);
    g_test_add_func("/solid/light-stays-put-while-the-volume-turns", test_light_stays_put_while_the_volume_turns);
    g_test_add_func("/solid/box-never-flattens-however-it-is-turned",
                    test_box_never_flattens_however_it_is_turned);
    g_test_add_func("/solid/nearer-shape-hides-the-farther", test_nearer_shape_hides_the_farther);
    g_test_add_func("/solid/front-view-is-the-coronal-slices-in-a-row",
                    test_front_view_is_the_coronal_slices_in_a_row);
    g_test_add_func("/solid/shape-cut-by-the-volumes-side-is-closed",
                    test_shape_cut_by_the_volumes_side_is_closed);
    g_test_add_func("/solid/voxels-further-apart-are-drawn-longer", test_voxels_further_apart_are_drawn_longer);
    g_test_add_func("/solid/draws-volumes-with-nothing-solid-and-flat-ones",
                    test_draws_volumes_with_nothing_solid_and_flat_ones);
    g_test_add_func("/solid/smooth-edges-blend-only-the-edges", test_smooth_edges_blend_only_the_edges);
    g_test_add_func("/solid/picture-is-the-same-every-time", test_picture_is_the_same_every_time);
    return g_test_run();
}
