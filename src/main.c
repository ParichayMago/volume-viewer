#include <gtk/gtk.h>
#include <stdlib.h>

#include "scroll.h"
#include "volume.h"

#define DEFAULT_VOLUME "fixtures/phantom.raw"

/* A held slice, brightness or contrast key steps once when it goes down,
 * then, after HOLD_DELAY_MS, at even intervals until it comes up. The viewer
 * times this itself because not every desktop repeats held keys. */
#define HOLD_DELAY_MS 400
#define SLICE_HOLD_INTERVAL_MS 40
/* Brightness and contrast have TONE_MAX steps either side of neutral, so they
 * go slowly enough to let go on a chosen one. */
#define TONE_HOLD_INTERVAL_MS 125

/* The line around the slice: enough to tell a black slice edge from the
 * black margins, and dimmer than anything in the slice worth looking at. */
#define OUTLINE_GREY (80 / 255.0)

/* The black the window opens with on every side of the slice, in pixels, so
 * that the whole outline shows from the start. */
#define OPENING_MARGIN 8

/* What a key steps. */
typedef enum { STEP_SLICE, STEP_BRIGHTNESS, STEP_CONTRAST } StepTarget;

typedef struct {
    Volume *vol;
    char *name;
    int z;
    int brightness, contrast;
    guint held_key; /* hardware keycode; meaningful while held_step is not 0 */
    StepTarget held_target;
    int held_step;
    guint hold_timer;
    double scroll_pending;
    cairo_surface_t *slice;
    GtkWidget *window;
    GtkWidget *canvas;
    GtkWidget *slider;
    GtkWidget *status;
} Viewer;

/* Redraws the slice and the texts around it from the viewer's current state. */
static void refresh(Viewer *viewer)
{
    const Volume *vol = viewer->vol;
    guint8 lut[256];
    g_autofree char *title = NULL;
    g_autofree char *status = NULL;

    volume_tone_lut(vol, viewer->brightness, viewer->contrast, lut);
    cairo_surface_flush(viewer->slice);
    volume_render_slice(vol, viewer->z, lut, (guint32 *)cairo_image_surface_get_data(viewer->slice),
                        cairo_image_surface_get_stride(viewer->slice));
    cairo_surface_mark_dirty(viewer->slice);

    title = g_strdup_printf("%s - slice %d of %d", viewer->name, viewer->z + 1, vol->nz);
    gtk_window_set_title(GTK_WINDOW(viewer->window), title);

    status = g_strdup_printf("Slice %d of %d (↑↓) • Brightness %s%d (←→) • Contrast %s%d ([ ]) • R resets",
                             viewer->z + 1, vol->nz, viewer->brightness > 0 ? "+" : "", viewer->brightness,
                             viewer->contrast > 0 ? "+" : "", viewer->contrast);
    gtk_label_set_text(GTK_LABEL(viewer->status), status);
    gtk_range_set_value(GTK_RANGE(viewer->slider), viewer->z + 1);

    gtk_widget_queue_draw(viewer->canvas);
}

static void show_slice(Viewer *viewer, int z)
{
    viewer->z = CLAMP(z, 0, viewer->vol->nz - 1);
    refresh(viewer);
}

/* Dragging the slider, or clicking along it, goes straight to that slice. */
static void on_slider_changed(GtkRange *slider, gpointer data)
{
    Viewer *viewer = data;
    int z = (int)(gtk_range_get_value(slider) + 0.5) - 1;

    if (z != viewer->z)
        show_slice(viewer, z);
}

/* Moves the slice, the brightness or the contrast by `by`, as far as its
 * range goes. Returns whether that was all the way. */
static gboolean take_step(Viewer *viewer, StepTarget target, int by)
{
    int *value = NULL, min = -TONE_MAX, max = TONE_MAX, wanted;

    switch (target) {
    case STEP_SLICE:
        value = &viewer->z;
        min = 0;
        max = viewer->vol->nz - 1;
        break;
    case STEP_BRIGHTNESS:
        value = &viewer->brightness;
        break;
    case STEP_CONTRAST:
        value = &viewer->contrast;
        break;
    }
    wanted = *value + by;
    *value = CLAMP(wanted, min, max);
    refresh(viewer);
    return *value == wanted;
}

static gboolean on_hold_timer(gpointer data)
{
    Viewer *viewer = data;
    guint interval = viewer->held_target == STEP_SLICE ? SLICE_HOLD_INTERVAL_MS : TONE_HOLD_INTERVAL_MS;

    /* Only the first wait is the long one. At either end of the range there
     * is nothing left to step to. */
    viewer->hold_timer = take_step(viewer, viewer->held_target, viewer->held_step)
                             ? g_timeout_add(interval, on_hold_timer, viewer)
                             : 0;
    return G_SOURCE_REMOVE;
}

static void release_held_key(Viewer *viewer)
{
    viewer->held_step = 0;
    if (viewer->hold_timer != 0) {
        g_source_remove(viewer->hold_timer);
        viewer->hold_timer = 0;
    }
}

static void press_step_key(Viewer *viewer, const GdkEventKey *event, StepTarget target, int by)
{
    /* Where the desktop does repeat a held key, its repeats arrive as more
     * presses of the key and would add to the viewer's own steps. */
    if (viewer->held_step != 0 && viewer->held_key == event->hardware_keycode)
        return;

    release_held_key(viewer);
    viewer->held_key = event->hardware_keycode;
    viewer->held_target = target;
    viewer->held_step = by;
    take_step(viewer, target, by);
    viewer->hold_timer = g_timeout_add(HOLD_DELAY_MS, on_hold_timer, viewer);
}

static gboolean on_draw(GtkWidget *widget, cairo_t *cr, gpointer data)
{
    Viewer *viewer = data;
    const Volume *vol = viewer->vol;
    int width = gtk_widget_get_allocated_width(widget);
    int height = gtk_widget_get_allocated_height(widget);
    int shown_w, shown_h, x, y;

    volume_fit_slice(vol, width, height, &shown_w, &shown_h);
    /* The slice sits in the middle of whatever the area has left over, on
     * whole pixels: its outer edges are not blended with the margins. */
    x = (width - shown_w) / 2;
    y = (height - shown_h) / 2;

    /* The margins are black whatever the desktop's theme. */
    cairo_set_source_rgb(cr, 0, 0, 0);
    cairo_paint(cr);

    /* The outline is one pixel wide and lies in the margins, so it covers no
     * voxel; a side of the slice that has no margin has no line either. */
    cairo_set_source_rgb(cr, OUTLINE_GREY, OUTLINE_GREY, OUTLINE_GREY);
    cairo_rectangle(cr, x - 1, y - 1, shown_w + 2, shown_h + 2);
    cairo_fill(cr);

    cairo_translate(cr, x, y);
    cairo_scale(cr, (double)shown_w / vol->nx, (double)shown_h / vol->ny);
    cairo_set_source_surface(cr, viewer->slice, 0, 0);
    /* Voxels stay crisp squares instead of being blurred together. */
    cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_NEAREST);
    cairo_rectangle(cr, 0, 0, vol->nx, vol->ny);
    cairo_fill(cr);
    return TRUE;
}

static gboolean on_key(GtkWidget *widget, GdkEventKey *event, gpointer data)
{
    Viewer *viewer = data;

    switch (event->keyval) {
    case GDK_KEY_Right:
        press_step_key(viewer, event, STEP_BRIGHTNESS, 1);
        return TRUE;
    case GDK_KEY_Left:
        press_step_key(viewer, event, STEP_BRIGHTNESS, -1);
        return TRUE;
    /* The braces are the bracket keys with Shift down on many layouts. */
    case GDK_KEY_bracketright:
    case GDK_KEY_braceright:
        press_step_key(viewer, event, STEP_CONTRAST, 1);
        return TRUE;
    case GDK_KEY_bracketleft:
    case GDK_KEY_braceleft:
        press_step_key(viewer, event, STEP_CONTRAST, -1);
        return TRUE;
    case GDK_KEY_r:
    case GDK_KEY_R:
        viewer->brightness = viewer->contrast = 0;
        refresh(viewer);
        return TRUE;
    case GDK_KEY_Up:
    case GDK_KEY_Page_Up:
        press_step_key(viewer, event, STEP_SLICE, 1);
        return TRUE;
    case GDK_KEY_Down:
    case GDK_KEY_Page_Down:
        press_step_key(viewer, event, STEP_SLICE, -1);
        return TRUE;
    case GDK_KEY_Home:
        show_slice(viewer, 0);
        return TRUE;
    case GDK_KEY_End:
        show_slice(viewer, viewer->vol->nz - 1);
        return TRUE;
    case GDK_KEY_q:
    case GDK_KEY_Escape:
        gtk_widget_destroy(viewer->window);
        return TRUE;
    default:
        return FALSE;
    }
}

static gboolean on_key_release(GtkWidget *widget, GdkEventKey *event, gpointer data)
{
    Viewer *viewer = data;

    if (viewer->held_step != 0 && viewer->held_key == event->hardware_keycode)
        release_held_key(viewer);
    return FALSE;
}

/* The release of a key held while the window loses the keyboard goes to
 * another window, so the hold ends here instead. */
static gboolean on_focus_out(GtkWidget *widget, GdkEventFocus *event, gpointer data)
{
    release_held_key(data);
    return FALSE;
}

static void on_destroy(GtkWidget *widget, gpointer data)
{
    release_held_key(data);
    gtk_main_quit();
}

static gboolean on_scroll(GtkWidget *widget, GdkEventScroll *event, gpointer data)
{
    Viewer *viewer = data;
    int step = 0;

    if (event->direction == GDK_SCROLL_UP)
        step = 1;
    else if (event->direction == GDK_SCROLL_DOWN)
        step = -1;
    else if (gdk_event_is_scroll_stop_event((GdkEvent *)event))
        viewer->scroll_pending = 0; /* each trackpad swipe starts afresh */
    else if (event->direction == GDK_SCROLL_SMOOTH)
        step = -scroll_notches(&viewer->scroll_pending, event->delta_y);

    if (step != 0)
        show_slice(viewer, viewer->z + step);
    return TRUE;
}

/* With no argument the bundled phantom is opened, whether the viewer was
 * started from the project directory or by the path of its binary. */
static char *default_volume_path(void)
{
    g_autofree char *exe = g_file_read_link("/proc/self/exe", NULL);

    if (!g_file_test(DEFAULT_VOLUME, G_FILE_TEST_EXISTS) && exe != NULL) {
        g_autofree char *dir = g_path_get_dirname(exe);
        g_autofree char *candidate = g_build_filename(dir, "..", DEFAULT_VOLUME, NULL);

        if (g_file_test(candidate, G_FILE_TEST_EXISTS))
            return g_steal_pointer(&candidate);
    }
    return g_strdup(DEFAULT_VOLUME);
}

int main(int argc, char **argv)
{
    Viewer viewer = { 0 };
    g_autofree char *path = NULL;
    g_autoptr(GError) error = NULL;
    GtkWidget *box;
    GtkCssProvider *css;
    int slider_height, status_height;
    int slice_w, slice_h, margin;

    if (!gtk_init_check(&argc, &argv)) {
        g_printerr("volume-viewer: cannot open a display (is DISPLAY or WAYLAND_DISPLAY set?)\n");
        return EXIT_FAILURE;
    }
    if (argc > 2) {
        g_printerr("usage: %s [volume.raw | volume.json]\n", argv[0]);
        return EXIT_FAILURE;
    }

    /* A click beside the slider's handle goes to the slice there. Desktops
     * can turn that off, and the click then moves one slice towards it. */
    g_object_set(gtk_settings_get_default(), "gtk-primary-button-warps-slider", TRUE, NULL);

    path = argc == 2 ? g_strdup(argv[1]) : default_volume_path();
    viewer.vol = volume_load(path, &error);
    if (viewer.vol == NULL) {
        g_printerr("volume-viewer: %s\n", error->message);
        return EXIT_FAILURE;
    }
    viewer.name = g_path_get_basename(path);
    viewer.slice = cairo_image_surface_create(CAIRO_FORMAT_RGB24, viewer.vol->nx, viewer.vol->ny);

    viewer.window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    g_signal_connect(viewer.window, "destroy", G_CALLBACK(on_destroy), &viewer);
    g_signal_connect(viewer.window, "key-press-event", G_CALLBACK(on_key), &viewer);
    g_signal_connect(viewer.window, "key-release-event", G_CALLBACK(on_key_release), &viewer);
    g_signal_connect(viewer.window, "focus-out-event", G_CALLBACK(on_focus_out), &viewer);

    box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(viewer.window), box);

    viewer.canvas = gtk_drawing_area_new();
    gtk_widget_add_events(viewer.canvas, GDK_SCROLL_MASK | GDK_SMOOTH_SCROLL_MASK);
    g_signal_connect(viewer.canvas, "draw", G_CALLBACK(on_draw), &viewer);
    g_signal_connect(viewer.canvas, "scroll-event", G_CALLBACK(on_scroll), &viewer);
    gtk_box_pack_start(GTK_BOX(box), viewer.canvas, TRUE, TRUE, 0);

    viewer.slider = gtk_scale_new(GTK_ORIENTATION_HORIZONTAL,
                                  gtk_adjustment_new(1, 1, viewer.vol->nz, 1, 1, 0));
    gtk_scale_set_draw_value(GTK_SCALE(viewer.slider), FALSE);
    gtk_range_set_round_digits(GTK_RANGE(viewer.slider), 0);
    /* The slider is for the pointer. Were it to take the keyboard focus, it
     * would show a focus ring and act on keys the viewer leaves unused. */
    gtk_widget_set_can_focus(viewer.slider, FALSE);
    /* Themes pad a slider to about three times the height of its handle. */
    css = gtk_css_provider_new();
    gtk_css_provider_load_from_data(css, "scale { padding-top: 6px; padding-bottom: 6px; }", -1, NULL);
    gtk_style_context_add_provider(gtk_widget_get_style_context(viewer.slider), GTK_STYLE_PROVIDER(css),
                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(css);
    g_signal_connect(viewer.slider, "value-changed", G_CALLBACK(on_slider_changed), &viewer);
    /* Scrolling over the slider counts notches the same way as over the
     * image, where the slider itself would move by fractions of a slice. */
    g_signal_connect(viewer.slider, "scroll-event", G_CALLBACK(on_scroll), &viewer);
    gtk_box_pack_start(GTK_BOX(box), viewer.slider, FALSE, FALSE, 0);

    viewer.status = gtk_label_new(NULL);
    /* Otherwise the full status text sets the window's minimum width. */
    gtk_label_set_ellipsize(GTK_LABEL(viewer.status), PANGO_ELLIPSIZE_END);
    g_object_set(viewer.status, "margin", 6, NULL);
    gtk_box_pack_start(GTK_BOX(box), viewer.status, FALSE, FALSE, 0);

    show_slice(&viewer, viewer.vol->nz / 2);
    gtk_widget_show_all(box);

    /* Open with the slice at the size it takes within 640 x 640 and a margin
     * around it. A slice of very few voxels would grow into that margin, so
     * it gets the widest margin it leaves alone. */
    gtk_widget_get_preferred_height(viewer.slider, NULL, &slider_height);
    gtk_widget_get_preferred_height(viewer.status, NULL, &status_height);
    volume_fit_slice(viewer.vol, 640, 640, &slice_w, &slice_h);
    for (margin = OPENING_MARGIN; margin > 0; margin--) {
        int w, h;

        volume_fit_slice(viewer.vol, slice_w + 2 * margin, slice_h + 2 * margin, &w, &h);
        if (w == slice_w && h == slice_h)
            break;
    }
    gtk_window_set_default_size(GTK_WINDOW(viewer.window), slice_w + 2 * margin,
                                slice_h + 2 * margin + slider_height + status_height);

    gtk_widget_show_all(viewer.window);
    gtk_main();

    cairo_surface_destroy(viewer.slice);
    volume_free(viewer.vol);
    g_free(viewer.name);
    return EXIT_SUCCESS;
}
