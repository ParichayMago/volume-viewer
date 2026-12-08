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
    volume_render_slice(vol, vol->nz / 2, lut, pixels, 40 * sizeof(guint32));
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

/* Background, box and sphere must stay clearly different greys at every
 * brightness and contrast setting, the extremes included. */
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

    g_assert_cmpint(bright[BACKGROUND], >, neutral[BACKGROUND] + 100);
    g_assert_cmpint(bright[BOX], >, neutral[BOX] + 40);
    g_assert_cmpint(dark[SPHERE], <, neutral[SPHERE] - 100);
    g_assert_cmpint(dark[BOX], <, neutral[BOX] - 40);

    g_assert_cmpint(flat[SPHERE] - flat[BACKGROUND], <, 180);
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

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/volume/loads-phantom", test_loads_phantom);
    g_test_add_func("/volume/loads-from-metadata-path", test_loads_from_metadata_path);
    g_test_add_func("/volume/opening-slice-shows-both-shapes", test_opening_slice_shows_both_shapes);
    g_test_add_func("/volume/shapes-stay-distinct-at-every-tone-setting",
                    test_shapes_stay_distinct_at_every_tone_setting);
    g_test_add_func("/volume/brightness-and-contrast-change-the-greys",
                    test_brightness_and_contrast_change_the_greys);
    g_test_add_func("/volume/rejects-wrong-size", test_rejects_wrong_size);
    g_test_add_func("/volume/rejects-missing-file", test_rejects_missing_file);
    return g_test_run();
}
