#include <glib.h>
#include <glib/gstdio.h>

#include "volume.h"

#define BACKGROUND 12
#define BOX 108
#define SPHERE 200

static void test_loads_phantom(void)
{
    g_autoptr(GError) error = NULL;
    Volume *vol = volume_load("fixtures/phantom.raw", &error);

    g_assert_no_error(error);
    g_assert_nonnull(vol);
    g_assert_cmpint(vol->nx, ==, 40);
    g_assert_cmpint(vol->ny, ==, 40);
    g_assert_cmpint(vol->nz, ==, 40);
    g_assert_cmpint(vol->min, ==, BACKGROUND);
    g_assert_cmpint(vol->max, ==, SPHERE);
    g_assert_cmpfloat(vol->spacing[0], ==, 1.0);
    volume_free(vol);
}

static void test_loads_from_metadata_path(void)
{
    g_autoptr(GError) error = NULL;
    Volume *vol = volume_load("fixtures/phantom.json", &error);

    g_assert_no_error(error);
    g_assert_nonnull(vol);
    g_assert_cmpint(volume_at(vol, 13, 17, 20), ==, SPHERE);
    g_assert_cmpint(volume_at(vol, 28, 19, 20), ==, BOX);
    volume_free(vol);
}

/* The slice the viewer opens on must show both shapes, with distinct greys. */
static void test_opening_slice_shows_both_shapes(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    guint32 pixels[40 * 40];
    guint8 lut[256];
    int black = 0, grey = 0, white = 0;

    g_assert_nonnull(vol);
    volume_tone_lut(vol, 0, 0, lut);
    volume_render_view(vol, VIEW_AXIAL, vol->nz / 2, lut, pixels, 40 * sizeof(guint32));
    for (int i = 0; i < 40 * 40; i++) {
        if (pixels[i] == 0xFF000000u)
            black++;
        else if (pixels[i] == 0xFFFFFFFFu)
            white++;
        else if (pixels[i] == 0xFF828282u)
            grey++;
    }
    g_assert_cmpint(white, >, 150);          /* disc through the sphere */
    g_assert_cmpint(grey, ==, 7 * 13);       /* section of the box */
    g_assert_cmpint(black + grey + white, ==, 40 * 40);
    volume_free(vol);
}

/* So must the coronal slice it opens on, where the box is square. */
static void test_opening_coronal_slice_shows_both_shapes(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    guint32 pixels[40 * 40];
    guint8 lut[256];
    int black = 0, grey = 0, white = 0;

    g_assert_nonnull(vol);
    g_assert_cmpint(volume_view_slices(vol, VIEW_CORONAL), ==, 40);
    volume_tone_lut(vol, 0, 0, lut);
    volume_render_view(vol, VIEW_CORONAL, volume_view_slices(vol, VIEW_CORONAL) / 2, lut, pixels,
                       40 * sizeof(guint32));
    for (int i = 0; i < 40 * 40; i++) {
        if (pixels[i] == 0xFF000000u)
            black++;
        else if (pixels[i] == 0xFFFFFFFFu)
            white++;
        else if (pixels[i] == 0xFF828282u)
            grey++;
    }
    g_assert_cmpint(white, >, 150);
    g_assert_cmpint(grey, ==, 7 * 7);
    g_assert_cmpint(black + grey + white, ==, 40 * 40);
    volume_free(vol);
}

/* A volume of 3 x 2 x 4 voxels in which every voxel's value gives its place:
 * x in the ones, y in the tens and z in the hundreds. */
static Volume *numbered_volume(void)
{
    Volume *vol = g_new0(Volume, 1);

    vol->nx = 3;
    vol->ny = 2;
    vol->nz = 4;
    vol->spacing[0] = vol->spacing[1] = vol->spacing[2] = 1.0;
    vol->data = g_malloc(3 * 2 * 4);
    for (int z = 0; z < 4; z++)
        for (int y = 0; y < 2; y++)
            for (int x = 0; x < 3; x++)
                vol->data[x + 3 * (y + 2 * z)] = x + 10 * y + 50 * z;
    vol->min = 0;
    vol->max = 162;
    return vol;
}

/* Renders one slice with every voxel value shown as itself, and returns the
 * value at the given column and row of it. */
static int rendered(const Volume *vol, View view, int index, int column, int row)
{
    guint32 pixels[4 * 4];
    guint8 lut[256];

    for (int v = 0; v < 256; v++)
        lut[v] = v;
    volume_render_view(vol, view, index, lut, pixels, 4 * sizeof(guint32));
    return pixels[column + 4 * row] & 0xFF;
}

/* An axial slice has x across and y down. A coronal slice has x across and z
 * up, with the first axial slice in its bottom row. */
static void test_views_are_laid_out_along_their_axes(void)
{
    Volume *vol = numbered_volume();
    int columns, rows;

    g_assert_cmpint(volume_view_slices(vol, VIEW_AXIAL), ==, 4);
    volume_view_size(vol, VIEW_AXIAL, &columns, &rows);
    g_assert_cmpint(columns, ==, 3);
    g_assert_cmpint(rows, ==, 2);
    g_assert_cmpint(rendered(vol, VIEW_AXIAL, 3, 0, 0), ==, 150);
    g_assert_cmpint(rendered(vol, VIEW_AXIAL, 3, 2, 0), ==, 152);
    g_assert_cmpint(rendered(vol, VIEW_AXIAL, 3, 0, 1), ==, 160);
    g_assert_cmpint(rendered(vol, VIEW_AXIAL, 0, 2, 1), ==, 12);

    g_assert_cmpint(volume_view_slices(vol, VIEW_CORONAL), ==, 2);
    volume_view_size(vol, VIEW_CORONAL, &columns, &rows);
    g_assert_cmpint(columns, ==, 3);
    g_assert_cmpint(rows, ==, 4);
    g_assert_cmpint(rendered(vol, VIEW_CORONAL, 1, 0, 0), ==, 160);
    g_assert_cmpint(rendered(vol, VIEW_CORONAL, 1, 2, 0), ==, 162);
    g_assert_cmpint(rendered(vol, VIEW_CORONAL, 1, 0, 3), ==, 10);
    g_assert_cmpint(rendered(vol, VIEW_CORONAL, 0, 2, 2), ==, 52);
    volume_free(vol);
}

/* The row of one view's slice that a slice of the other view cuts through
 * shows that slice's voxels, and a row leads back to the slice that cuts
 * through it. */
static void test_rows_and_slices_of_the_two_views_correspond(void)
{
    Volume *vol = numbered_volume();

    /* Coronal slices are the rows of an axial slice, from the top. */
    for (int y = 0; y < 2; y++) {
        int row = volume_view_cross(vol, VIEW_AXIAL, y);

        g_assert_cmpint(row, ==, y);
        g_assert_cmpint(volume_view_cross(vol, VIEW_AXIAL, row), ==, y);
        for (int x = 0; x < 3; x++)
            g_assert_cmpint(rendered(vol, VIEW_AXIAL, 2, x, row), ==, rendered(vol, VIEW_CORONAL, y, x, 1));
    }
    /* Axial slices are the rows of a coronal slice, from the bottom. */
    for (int z = 0; z < 4; z++) {
        int row = volume_view_cross(vol, VIEW_CORONAL, z);

        g_assert_cmpint(row, ==, 3 - z);
        g_assert_cmpint(volume_view_cross(vol, VIEW_CORONAL, row), ==, z);
        for (int x = 0; x < 3; x++)
            g_assert_cmpint(rendered(vol, VIEW_CORONAL, 1, x, row), ==, rendered(vol, VIEW_AXIAL, z, x, 1));
    }
    volume_free(vol);
}

/* Background, box and sphere must stay clearly different greys at every
 * brightness and contrast setting, the extremes included, and the background
 * must stay black. */
static void test_shapes_stay_distinct_at_every_tone_setting(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    int smallest_gap = 255;

    g_assert_nonnull(vol);
    for (int brightness = -TONE_MAX; brightness <= TONE_MAX; brightness++) {
        for (int contrast = -TONE_MAX; contrast <= TONE_MAX; contrast++) {
            guint8 lut[256];

            volume_tone_lut(vol, brightness, contrast, lut);
            for (int v = 1; v < 256; v++)
                g_assert_cmpint(lut[v], >=, lut[v - 1]);
            g_assert_cmpint(lut[BACKGROUND], ==, 0);
            smallest_gap = MIN(smallest_gap, lut[BOX] - lut[BACKGROUND]);
            smallest_gap = MIN(smallest_gap, lut[SPHERE] - lut[BOX]);
        }
    }
    g_assert_cmpint(smallest_gap, >=, 32);
    volume_free(vol);
}

static void test_brightness_and_contrast_change_the_greys(void)
{
    Volume *vol = volume_load("fixtures/phantom.raw", NULL);
    guint8 neutral[256], bright[256], dark[256], flat[256], steep[256], beyond[256];

    g_assert_nonnull(vol);
    volume_tone_lut(vol, 0, 0, neutral);
    volume_tone_lut(vol, TONE_MAX, 0, bright);
    volume_tone_lut(vol, -TONE_MAX, 0, dark);
    volume_tone_lut(vol, 0, -TONE_MAX, flat);
    volume_tone_lut(vol, 0, TONE_MAX, steep);
    volume_tone_lut(vol, TONE_MAX + 5, 0, beyond);

    g_assert_cmpint(neutral[BACKGROUND], ==, 0);
    g_assert_cmpint(neutral[BOX], ==, 130);
    g_assert_cmpint(neutral[SPHERE], ==, 255);

    /* Brighter lifts the greys and leaves black and white where they are. */
    g_assert_cmpint(bright[BACKGROUND], ==, 0);
    g_assert_cmpint(bright[SPHERE], ==, 255);
    g_assert_cmpint(bright[BOX], >, neutral[BOX] + 40);
    g_assert_cmpint(bright[60], >, neutral[60] + 40);
    g_assert_cmpint(dark[SPHERE], <, neutral[SPHERE] - 100);
    g_assert_cmpint(dark[BOX], <, neutral[BOX] - 40);

    /* Less contrast brings the greys closer together and raises none. */
    g_assert_cmpint(flat[SPHERE] - flat[BOX], <, neutral[SPHERE] - neutral[BOX] - 30);
    for (int v = 0; v < 256; v++)
        g_assert_cmpint(flat[v], <=, neutral[v]);
    /* More contrast pulls values further from mid-grey. */
    g_assert_cmpint(steep[60], <, neutral[60] - 15);
    g_assert_cmpint(steep[160], >, neutral[160] + 15);

    g_assert_cmpmem(beyond, 256, bright, 256);
    volume_free(vol);
}

static void test_rejects_wrong_size(void)
{
    g_autoptr(GError) error = NULL;
    g_autofree char *dir = g_dir_make_tmp("volume-test-XXXXXX", NULL);
    g_autofree char *raw = g_build_filename(dir, "short.raw", NULL);
    g_autofree char *json = g_build_filename(dir, "short.json", NULL);

    g_assert_true(g_file_set_contents(raw, "abc", 3, NULL));
    g_assert_true(g_file_set_contents(json, "{\"dimensions\": [2, 2, 2], \"type\": \"uint8\"}", -1, NULL));

    g_assert_null(volume_load(raw, &error));
    g_assert_nonnull(error);
    g_assert_nonnull(g_strstr_len(error->message, -1, "3 bytes"));

    g_remove(raw);
    g_remove(json);
    g_rmdir(dir);
}

static void test_rejects_missing_file(void)
{
    g_autoptr(GError) error = NULL;

    g_assert_null(volume_load("fixtures/does-not-exist.raw", &error));
    g_assert_nonnull(error);
}

/* Checks the size at which the axial slice is shown in an area of `width` x
 * `height`, in a volume whose coronal slice is the lower of the two. */
static void expect_fit(const Volume *vol, int width, int height, int want_w, int want_h)
{
    int shown[3] = { -1, -1, -1 };

    volume_fit(vol, width, height, shown);
    g_assert_cmpint(shown[0], ==, want_w);
    g_assert_cmpint(shown[1], ==, want_h);
    g_assert_cmpint(shown[2], <=, shown[1]);
}

/* A slice is shown at the largest whole number of pixels a voxel at which
 * all of it fits. */
static void test_slice_fits_at_whole_pixels_a_voxel(void)
{
    Volume square = { .nx = 40, .ny = 40, .nz = 1, .spacing = { 1, 1, 1 } };
    Volume oblong = { .nx = 50, .ny = 20, .nz = 1, .spacing = { 0.7, 0.7, 1 } };

    expect_fit(&square, 640, 640, 640, 640);
    expect_fit(&square, 900, 449, 440, 440); /* 11.2 pixels a voxel fit */
    expect_fit(&square, 400, 649, 400, 400);
    expect_fit(&square, 439, 2000, 400, 400);
    expect_fit(&square, 40, 79, 40, 40);

    expect_fit(&oblong, 400, 700, 400, 160);
    expect_fit(&oblong, 640, 640, 600, 240);
    expect_fit(&oblong, 2000, 59, 100, 40);
}

/* Voxels twice as long as wide take twice as many pixels that way; other
 * shapes take the nearest whole numbers of pixels. */
static void test_slice_fit_follows_the_spacing(void)
{
    Volume doubled = { .nx = 40, .ny = 20, .nz = 1, .spacing = { 0.5, 1, 1 } };
    Volume uneven = { .nx = 40, .ny = 20, .nz = 1, .spacing = { 1, 1.4, 1 } };

    expect_fit(&doubled, 400, 400, 400, 400);
    expect_fit(&doubled, 130, 400, 120, 120);

    expect_fit(&uneven, 1000, 1000, 1000, 700); /* 25 x 35 pixels a voxel */
    expect_fit(&uneven, 400, 400, 400, 280);
    /* 3 x 4 pixels a voxel fit although 3 x 4.2 would not. */
    expect_fit(&uneven, 120, 81, 120, 80);
}

/* An area with less than a pixel a voxel still gets the whole slice. */
static void test_slice_fits_a_small_area_whole(void)
{
    Volume vol = { .nx = 40, .ny = 20, .nz = 1, .spacing = { 1, 1, 1 } };

    expect_fit(&vol, 30, 100, 30, 15);
    expect_fit(&vol, 100, 10, 20, 10);
    expect_fit(&vol, 1, 1, 1, 1);
}

static void expect_fit_of_both(const Volume *vol, int width, int height, int want_x, int want_y, int want_z)
{
    int shown[3] = { -1, -1, -1 };

    volume_fit(vol, width, height, shown);
    g_assert_cmpint(shown[0], ==, want_x);
    g_assert_cmpint(shown[1], ==, want_y);
    g_assert_cmpint(shown[2], ==, want_z);
}

/* The axial and the coronal slice are shown at one scale, the largest at
 * which the taller of them fits as well. */
static void test_both_slices_fit_at_one_scale(void)
{
    Volume cube = { .nx = 40, .ny = 40, .nz = 40, .spacing = { 1, 1, 1 } };
    Volume deep = { .nx = 40, .ny = 20, .nz = 60, .spacing = { 1, 1, 1 } };
    Volume thick = { .nx = 64, .ny = 48, .nz = 12, .spacing = { 1, 1, 4 } };
    Volume fine = { .nx = 40, .ny = 40, .nz = 100, .spacing = { 1, 1, 0.5 } };

    expect_fit_of_both(&cube, 640, 640, 640, 640, 640);
    expect_fit_of_both(&cube, 900, 449, 440, 440, 440);

    /* The coronal slice is the taller one and decides. */
    expect_fit_of_both(&deep, 640, 640, 400, 200, 600);
    expect_fit_of_both(&deep, 100, 640, 80, 40, 120);

    /* Slices 4 voxels apart are 4 times as many pixels thick. */
    expect_fit_of_both(&thick, 640, 640, 640, 480, 480);
    expect_fit_of_both(&thick, 640, 470, 576, 432, 432);

    /* Slices half a voxel apart are a whole pixel thick at the least. */
    expect_fit_of_both(&fine, 640, 640, 480, 480, 600);
    expect_fit_of_both(&fine, 100, 100, 80, 80, 100);

    /* With less than a pixel a voxel both slices are still whole. */
    expect_fit_of_both(&deep, 30, 30, 20, 10, 30);
    expect_fit_of_both(&fine, 60, 300, 60, 60, 75);
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/volume/loads-phantom", test_loads_phantom);
    g_test_add_func("/volume/loads-from-metadata-path", test_loads_from_metadata_path);
    g_test_add_func("/volume/opening-slice-shows-both-shapes", test_opening_slice_shows_both_shapes);
    g_test_add_func("/volume/opening-coronal-slice-shows-both-shapes",
                    test_opening_coronal_slice_shows_both_shapes);
    g_test_add_func("/volume/views-are-laid-out-along-their-axes", test_views_are_laid_out_along_their_axes);
    g_test_add_func("/volume/rows-and-slices-of-the-two-views-correspond",
                    test_rows_and_slices_of_the_two_views_correspond);
    g_test_add_func("/volume/shapes-stay-distinct-at-every-tone-setting",
                    test_shapes_stay_distinct_at_every_tone_setting);
    g_test_add_func("/volume/brightness-and-contrast-change-the-greys",
                    test_brightness_and_contrast_change_the_greys);
    g_test_add_func("/volume/slice-fits-at-whole-pixels-a-voxel", test_slice_fits_at_whole_pixels_a_voxel);
    g_test_add_func("/volume/slice-fit-follows-the-spacing", test_slice_fit_follows_the_spacing);
    g_test_add_func("/volume/slice-fits-a-small-area-whole", test_slice_fits_a_small_area_whole);
    g_test_add_func("/volume/both-slices-fit-at-one-scale", test_both_slices_fit_at_one_scale);
    g_test_add_func("/volume/rejects-wrong-size", test_rejects_wrong_size);
    g_test_add_func("/volume/rejects-missing-file", test_rejects_missing_file);
    return g_test_run();
}
