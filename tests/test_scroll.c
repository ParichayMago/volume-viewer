#include <glib.h>

#include "scroll.h"

static void test_whole_notches(void)
{
    double pending = 0;

    g_assert_cmpint(scroll_notches(&pending, 1.0), ==, 1);
    g_assert_cmpint(scroll_notches(&pending, 1.0), ==, 1);
    g_assert_cmpint(scroll_notches(&pending, -1.0), ==, -1);
    g_assert_cmpint(scroll_notches(&pending, 3.0), ==, 3);
    g_assert_cmpfloat(pending, ==, 0);
}

/* A trackpad swipe: many small distances, each far less than a notch. */
static void test_small_parts_add_up(void)
{
    double pending = 0;
    int notches = 0;

    for (int i = 0; i < 25; i++) {
        int now = scroll_notches(&pending, 0.1);

        g_assert_cmpint(now, >=, 0);
        g_assert_cmpint(now, <=, 1);
        notches += now;
    }
    g_assert_cmpint(notches, ==, 2);
    g_assert_cmpfloat_with_epsilon(pending, 0.5, 1e-9);
}

/* A high-resolution wheel sends each notch in equal parts, and the notch has
 * to come with the last part even where the parts' sum is rounded below 1. */
static void test_notch_in_equal_parts(void)
{
    for (int parts = 2; parts <= 120; parts++) {
        double pending = 0;

        for (int notch = 0; notch < 50; notch++) {
            for (int part = 1; part <= parts; part++)
                g_assert_cmpint(scroll_notches(&pending, -1.0 / parts), ==, part == parts ? -1 : 0);
        }
    }
}

static void test_remainder_carries_over(void)
{
    double pending = 0;

    g_assert_cmpint(scroll_notches(&pending, 1.5), ==, 1);
    g_assert_cmpint(scroll_notches(&pending, 1.5), ==, 2);
    g_assert_cmpint(scroll_notches(&pending, -2.75), ==, -2);
    g_assert_cmpint(scroll_notches(&pending, -0.25), ==, -1);
    g_assert_cmpfloat(pending, ==, 0);
}

static void test_turning_round_starts_afresh(void)
{
    double pending = 0;

    g_assert_cmpint(scroll_notches(&pending, 0.9), ==, 0);
    g_assert_cmpint(scroll_notches(&pending, -0.9), ==, 0);
    g_assert_cmpint(scroll_notches(&pending, -0.2), ==, -1);
    g_assert_cmpint(scroll_notches(&pending, 0.9), ==, 0);
    g_assert_cmpint(scroll_notches(&pending, 0.2), ==, 1);
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/scroll/whole-notches", test_whole_notches);
    g_test_add_func("/scroll/small-parts-add-up", test_small_parts_add_up);
    g_test_add_func("/scroll/notch-in-equal-parts", test_notch_in_equal_parts);
    g_test_add_func("/scroll/remainder-carries-over", test_remainder_carries_over);
    g_test_add_func("/scroll/turning-round-starts-afresh", test_turning_round_starts_afresh);
    return g_test_run();
}
