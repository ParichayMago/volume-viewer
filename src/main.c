#include <gtk/gtk.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "scroll.h"
#include "solid.h"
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

/* The line around a slice: enough to tell a black slice edge from the
 * black margins, and dimmer than anything in the slice worth looking at. */
#define OUTLINE_GREY (80 / 255.0)

/* Each slice has a mark in the margin at either end of the row where the
 * other view's slice cuts through it. No voxel has a colour, so the mark
 * cannot be taken for one. */
#define MARK_COLOUR 1.0, 0.75, 0.0
#define MARK_LENGTH 6

/* A click in one view leaves a crosshair in the other on the voxel clicked.
 * Its four arms are this long and begin this far from the voxel, which they
 * leave uncovered. They are in the marks' colour, with a black edge one pixel
 * wide that keeps them in sight on white. */
#define CROSS_ARM 6
#define CROSS_GAP 2

/* Each view has a border this wide around its image, slider and caption.
 * Around the view whose slices the keys step it is in the theme's highlight
 * colour, or in ACTIVE_COLOUR where the theme names none; around the other it
 * is left as window background. Slices that fill their image areas would
 * otherwise run into each other. */
#define PANE_BORDER 3
#define ACTIVE_COLOUR { 0.21, 0.52, 0.89, 1.0 }

/* The 3D view shows the volume as large as lets it turn every way inside its
 * image area with SOLID_MARGIN pixels to spare. Lines mark the edges of the
 * volume: those round its outline in the slices' outline grey, and those
 * that meet at its far corner, behind the shapes, in FAR_EDGE_GREY. */
#define SOLID_MARGIN 8
#define FAR_EDGE_GREY (48 / 255.0)

/* Three arms in a corner of the 3D view point the way x, y and z run in the
 * volume as it is turned. They are AXIS_ARM pixels long and have their
 * letters at the ends. */
#define AXIS_ARM 22
#define AXIS_GREY (150 / 255.0)
#define AXIS_FONT_SIZE 11

/* A drag across the whole width of the 3D view turns the volume this many
 * degrees. Its near side then moves about half as far as the pointer does,
 * which lets a small movement of the hand make a small turn. */
#define DRAG_TURN 60.0

/* A picture of the volume that takes longer to draw than HURRY_MS is drawn
 * with fewer pixels while a drag is turning it, and drawn whole again once
 * the pointer has been still for SETTLE_MS or the button has come up. */
#define HURRY_MS 25
#define SETTLE_MS 150
#define COARSEST 4

/* The slices' two columns of the window, and the 3D view's. */
#define COLUMNS (VIEW_COUNT + 1)

/* The window opens with each slice at the size it takes within OPENING_SLICE
 * pixels each way, or within the room the screen has for the three columns
 * side by side, and with OPENING_MARGIN pixels of black on every side of
 * each, so that the whole outline shows from the start. */
#define OPENING_SLICE 640
#define OPENING_MARGIN 8
/* What the desktop's title bar and window borders are taken to need of the
 * screen. */
#define FRAME_WIDTH 16
#define FRAME_HEIGHT 48

/* The status line while it says why a file could not be shown: white on
 * red, which no theme gives the line otherwise, and as tall as ever. */
#define FAILURE_CSS "label.failure { background-color: #c01c28; color: white; }"

/* What a key steps. */
typedef enum { STEP_SLICE, STEP_BRIGHTNESS, STEP_CONTRAST } StepTarget;

typedef struct Viewer Viewer;

/* One of the two slice views: the slice it shows and the widgets it has. */
typedef struct {
    Viewer *viewer;
    View view;
    int index;        /* the slice shown, from 0 */
    gboolean picking; /* the button went down on the slice and is still down */
    /* The crosshair on the voxel last clicked in the other view: the slice of
     * this view that voxel is in, and its column and row there. cross_slice
     * is -1 while this view has none. */
    int cross_slice, cross_column, cross_row;
    double scroll_pending;
    cairo_surface_t *slice;
    GtkWidget *canvas;
    GtkWidget *slider;
    GtkWidget *caption;
    GtkWidget *frame; /* holds the others, with the border around them */
} Pane;

/* What a picture of the volume in the 3D view shows. */
typedef struct {
    Turn turn;
    int brightness, contrast;
    int size;   /* pixels across and down */
    int coarse; /* how many times larger it is to be drawn */
} Picture;

struct Viewer {
    Volume *vol;
    char *path; /* the file the volume was opened by */
    char *name; /* that file's name without its folder, for the title */
    Pane panes[VIEW_COUNT];
    Pane *active; /* the pane the pointer was over last; the keys step its slices */
    int brightness, contrast;
    /* The 3D view: the way the volume is turned, and the last picture drawn
     * of it, which is kept for as long as it is what the view has to show. */
    Solid *solid;
    Turn turn;
    gboolean turning;      /* the button went down on the 3D view and is still down */
    double turn_x, turn_y; /* where the pointer was when the volume last followed it */
    gboolean hurried;      /* a drag is turning the volume right now */
    guint settle_timer;
    double picture_ms; /* how long the last whole picture took to draw */
    cairo_surface_t *picture;
    Picture shown;
    GtkWidget *solid_canvas;
    guint held_key; /* hardware keycode; meaningful while held_step is not 0 */
    StepTarget held_target;
    Pane *held_pane; /* the pane a held slice key steps */
    int held_step;
    guint hold_timer;
    GtkWidget *window;
    GtkWidget *status;
    /* Why the file last picked could not be shown. The status line says so
     * until the viewer is next used. */
    char *failure;
    GtkWidget *chooser; /* the file picker, while it is open */
    GFile *folder;      /* where a volume was last picked, once that is known */
};

static const char *const view_names[VIEW_COUNT] = { "Axial", "Coronal" };
/* The views' names in the window's title. The window test finds the image
 * areas by them as well. */
static const char *const view_ids[VIEW_COUNT] = { "axial", "coronal" };
/* The views from left to right in the window. */
static const View view_order[VIEW_COUNT] = { VIEW_CORONAL, VIEW_AXIAL };

static Pane *other_pane(const Pane *pane)
{
    return &pane->viewer->panes[pane->view == VIEW_AXIAL ? VIEW_CORONAL : VIEW_AXIAL];
}

/* Names each view and its slice under it. The view whose slices the keys
 * step stands out, and the keys' hint goes with it. */
static void update_captions(Viewer *viewer)
{
    for (int view = 0; view < VIEW_COUNT; view++) {
        const Pane *pane = &viewer->panes[view];
        g_autofree char *caption =
            g_markup_printf_escaped(pane == viewer->active ? "<b>%s %d of %d</b> (↑↓)" : "%s %d of %d",
                                    view_names[view], pane->index + 1,
                                    volume_view_slices(viewer->vol, pane->view));

        gtk_label_set_markup(GTK_LABEL(pane->caption), caption);
    }
}

/* Redraws both slices and the texts around them from the viewer's current
 * state. */
static void refresh(Viewer *viewer)
{
    const Volume *vol = viewer->vol;
    guint8 lut[256];
    g_autoptr(GString) title = g_string_new(viewer->name);
    g_autofree char *status = NULL;

    volume_tone_lut(vol, viewer->brightness, viewer->contrast, lut);
    for (int view = 0; view < VIEW_COUNT; view++) {
        Pane *pane = &viewer->panes[view];

        cairo_surface_flush(pane->slice);
        volume_render_view(vol, pane->view, pane->index, lut,
                           (guint32 *)cairo_image_surface_get_data(pane->slice),
                           cairo_image_surface_get_stride(pane->slice));
        cairo_surface_mark_dirty(pane->slice);

        gtk_range_set_value(GTK_RANGE(pane->slider), pane->index + 1);
        gtk_widget_queue_draw(pane->canvas);
    }
    /* The shapes in the 3D view have the slices' brightness and contrast. */
    gtk_widget_queue_draw(viewer->solid_canvas);
    update_captions(viewer);

    for (int place = 0; place < VIEW_COUNT; place++) {
        const Pane *pane = &viewer->panes[view_order[place]];

        g_string_append_printf(title, "%s %s %d of %d", place == 0 ? " -" : ",", view_ids[pane->view],
                               pane->index + 1, volume_view_slices(vol, pane->view));
    }
    gtk_window_set_title(GTK_WINDOW(viewer->window), title->str);

    status = g_strdup_printf("Brightness %s%d (←→) • Contrast %s%d ([ ]) • R resets • "
                             "Click in a slice to move the other one there • Ctrl+O opens another volume",
                             viewer->brightness > 0 ? "+" : "", viewer->brightness,
                             viewer->contrast > 0 ? "+" : "", viewer->contrast);
    /* A failure takes the line over, in the colours FAILURE_CSS gives it.
     * One too long for the window keeps its ends, which name the file and
     * the reason, and is whole in the tooltip. */
    gtk_label_set_text(GTK_LABEL(viewer->status), viewer->failure != NULL ? viewer->failure : status);
    gtk_label_set_ellipsize(GTK_LABEL(viewer->status),
                            viewer->failure != NULL ? PANGO_ELLIPSIZE_MIDDLE : PANGO_ELLIPSIZE_END);
    gtk_widget_set_tooltip_text(viewer->status, viewer->failure);
    if (viewer->failure != NULL)
        gtk_style_context_add_class(gtk_widget_get_style_context(viewer->status), "failure");
    else
        gtk_style_context_remove_class(gtk_widget_get_style_context(viewer->status), "failure");
}

/* Takes the message about a file that could not be shown off the status
 * line. It has been seen by the time the viewer is used again. */
static void forget_failure(Viewer *viewer)
{
    if (viewer->failure == NULL)
        return;
    g_clear_pointer(&viewer->failure, g_free);
    refresh(viewer);
}

static void show_slice(Pane *pane, int index)
{
    pane->index = CLAMP(index, 0, volume_view_slices(pane->viewer->vol, pane->view) - 1);
    refresh(pane->viewer);
}

/* Dragging a slider, or clicking along it, goes straight to that slice. */
static void on_slider_changed(GtkRange *slider, gpointer data)
{
    Pane *pane = data;
    int index = (int)(gtk_range_get_value(slider) + 0.5) - 1;

    if (index != pane->index) {
        forget_failure(pane->viewer);
        show_slice(pane, index);
    }
}

/* Moves the brightness, the contrast or the slice of the pane the key went
 * down in by `by`, as far as its range goes. Returns whether that was all
 * the way. */
static gboolean take_step(Viewer *viewer, StepTarget target, int by)
{
    int *value = NULL, min = -TONE_MAX, max = TONE_MAX, wanted;

    switch (target) {
    case STEP_SLICE:
        value = &viewer->held_pane->index;
        min = 0;
        max = volume_view_slices(viewer->vol, viewer->held_pane->view) - 1;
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
    /* A held key stays with the view it began in wherever the pointer goes. */
    viewer->held_pane = viewer->active;
    viewer->held_step = by;
    take_step(viewer, target, by);
    viewer->hold_timer = g_timeout_add(HOLD_DELAY_MS, on_hold_timer, viewer);
}

/* Finds where in its image area the pane's slice is drawn. Both slices are
 * drawn at the one scale, the largest at which each fits its own area. Each
 * sits in the middle of whatever its area has left over, on whole pixels:
 * its outer edges are not blended with the margins. */
static void slice_area(const Pane *pane, GdkRectangle *area)
{
    const Viewer *viewer = pane->viewer;
    int width = G_MAXINT, height = G_MAXINT, shown[3];

    /* A window an odd number of pixels wide gives one area a pixel more. */
    for (int view = 0; view < VIEW_COUNT; view++) {
        width = MIN(width, gtk_widget_get_allocated_width(viewer->panes[view].canvas));
        height = MIN(height, gtk_widget_get_allocated_height(viewer->panes[view].canvas));
    }
    volume_fit(viewer->vol, width, height, shown);
    area->width = shown[0];
    area->height = shown[pane->view == VIEW_AXIAL ? 1 : 2];
    area->x = (gtk_widget_get_allocated_width(pane->canvas) - area->width) / 2;
    area->y = (gtk_widget_get_allocated_height(pane->canvas) - area->height) / 2;
}

/* Draws the crosshair around the voxel in the given column and row of a
 * slice of columns x rows voxels that is drawn in `area`. Nothing of it is
 * drawn outside the slice. */
static void draw_crosshair(cairo_t *cr, const GdkRectangle *area, int columns, int rows, int column, int row)
{
    int left = area->x + column * area->width / columns;
    int right = MAX(area->x + (column + 1) * area->width / columns, left + 1);
    int top = area->y + row * area->height / rows;
    int bottom = MAX(area->y + (row + 1) * area->height / rows, top + 1);
    /* An arm is as many pixels thick, one or two, as put it in the middle of
     * the voxel. */
    int across = 2 - (right - left) % 2;
    int down = 2 - (bottom - top) % 2;
    int x = left + (right - left - across) / 2;
    int y = top + (bottom - top - down) / 2;

    cairo_save(cr);
    cairo_rectangle(cr, area->x, area->y, area->width, area->height);
    cairo_clip(cr);
    /* First the arms a pixel larger all round in black, then the arms. */
    for (int edge = 1; edge >= 0; edge--) {
        if (edge)
            cairo_set_source_rgb(cr, 0, 0, 0);
        else
            cairo_set_source_rgb(cr, MARK_COLOUR);
        cairo_rectangle(cr, left - CROSS_GAP - CROSS_ARM - edge, y - edge, CROSS_ARM + 2 * edge, down + 2 * edge);
        cairo_rectangle(cr, right + CROSS_GAP - edge, y - edge, CROSS_ARM + 2 * edge, down + 2 * edge);
        cairo_rectangle(cr, x - edge, top - CROSS_GAP - CROSS_ARM - edge, across + 2 * edge, CROSS_ARM + 2 * edge);
        cairo_rectangle(cr, x - edge, bottom + CROSS_GAP - edge, across + 2 * edge, CROSS_ARM + 2 * edge);
        cairo_fill(cr);
    }
    cairo_restore(cr);
}

static gboolean on_draw(GtkWidget *widget, cairo_t *cr, gpointer data)
{
    Pane *pane = data;
    const Volume *vol = pane->viewer->vol;
    GdkRectangle area;
    int columns, rows, mark, mark_top, mark_bottom;

    slice_area(pane, &area);
    volume_view_size(vol, pane->view, &columns, &rows);

    /* The margins are black whatever the desktop's theme. */
    cairo_set_source_rgb(cr, 0, 0, 0);
    cairo_paint(cr);

    /* The outline is one pixel wide and lies in the margins, so it covers no
     * voxel; a side of the slice that has no margin has no line either. */
    cairo_set_source_rgb(cr, OUTLINE_GREY, OUTLINE_GREY, OUTLINE_GREY);
    cairo_rectangle(cr, area.x - 1, area.y - 1, area.width + 2, area.height + 2);
    cairo_fill(cr);

    /* The marks lie in the margins as well, level with the row of voxels
     * the other view's slice cuts through and as tall as that row. */
    mark = volume_view_cross(vol, pane->view, other_pane(pane)->index);
    mark_top = area.y + mark * area.height / rows;
    mark_bottom = area.y + (mark + 1) * area.height / rows;
    cairo_set_source_rgb(cr, MARK_COLOUR);
    cairo_rectangle(cr, area.x - MARK_LENGTH, mark_top, area.width + 2 * MARK_LENGTH,
                    MAX(mark_bottom - mark_top, 1));
    cairo_fill(cr);

    cairo_save(cr);
    cairo_translate(cr, area.x, area.y);
    cairo_scale(cr, (double)area.width / columns, (double)area.height / rows);
    cairo_set_source_surface(cr, pane->slice, 0, 0);
    /* Voxels stay crisp squares instead of being blurred together. */
    cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_NEAREST);
    cairo_rectangle(cr, 0, 0, columns, rows);
    cairo_fill(cr);
    cairo_restore(cr);

    /* The voxel clicked is in one slice of this view only. */
    if (pane->cross_slice == pane->index)
        draw_crosshair(cr, &area, columns, rows, pane->cross_column, pane->cross_row);
    return TRUE;
}

static void redraw(Viewer *viewer)
{
    for (int view = 0; view < VIEW_COUNT; view++)
        gtk_widget_queue_draw(viewer->panes[view].canvas);
}

/* Makes the pane the one whose slices the keys step, and marks it. */
static void set_active(Pane *pane)
{
    Viewer *viewer = pane->viewer;

    if (viewer->active == pane)
        return;
    viewer->active = pane;
    update_captions(viewer);
    for (int view = 0; view < VIEW_COUNT; view++)
        gtk_widget_queue_draw(viewer->panes[view].frame);
}

/* The scale the slices are drawn at depends on both image areas. */
static void on_canvas_resized(GtkWidget *widget, GdkRectangle *allocation, gpointer data)
{
    redraw(data);
}

/* Takes the voxel of the pane's slice at `x`, `y` of the pane's image area,
 * or the voxel of the slice nearest to there. The other view moves to its
 * slice through that voxel's row and has the crosshair on the voxel there,
 * and is from then on the only view with one. */
static void pick_voxel(Pane *pane, double x, double y)
{
    const Volume *vol = pane->viewer->vol;
    Pane *other = other_pane(pane);
    GdkRectangle area;
    int columns, rows, column, row, index;

    slice_area(pane, &area);
    volume_view_size(vol, pane->view, &columns, &rows);
    column = (int)floor((x - area.x) * columns / area.width);
    row = (int)floor((y - area.y) * rows / area.height);
    index = volume_view_cross(vol, pane->view, CLAMP(row, 0, rows - 1));

    pane->cross_slice = -1;
    other->cross_slice = index;
    other->cross_column = CLAMP(column, 0, columns - 1);
    /* The pane's own slice is a row of the other view's. */
    other->cross_row = volume_view_cross(vol, other->view, pane->index);

    /* A drag reports the pointer many times within one row, where only the
     * crosshair moves. */
    if (index != other->index)
        show_slice(other, index);
    else
        redraw(pane->viewer);
}

static gboolean on_button_press(GtkWidget *widget, GdkEventButton *event, gpointer data)
{
    Pane *pane = data;
    GdkRectangle area;

    forget_failure(pane->viewer);
    /* The keys follow a click, whether or not the desktop reported the
     * pointer coming over the view first. */
    set_active(pane);

    /* A double click sends its second press again as an event of its own. */
    if (event->button != GDK_BUTTON_PRIMARY || event->type != GDK_BUTTON_PRESS)
        return FALSE;

    /* The margins belong to no slice. */
    slice_area(pane, &area);
    pane->picking = event->x >= area.x && event->x < area.x + area.width && event->y >= area.y &&
                    event->y < area.y + area.height;
    if (pane->picking)
        pick_voxel(pane, event->x, event->y);
    return TRUE;
}

/* With the button still down the other view and its crosshair follow the
 * pointer, and stay on the slice's nearest voxel while the pointer is past
 * the slice's edge. */
static gboolean on_motion(GtkWidget *widget, GdkEventMotion *event, gpointer data)
{
    Pane *pane = data;

    if (pane->picking && (event->state & GDK_BUTTON1_MASK))
        pick_voxel(pane, event->x, event->y);
    return TRUE;
}

static gboolean on_button_release(GtkWidget *widget, GdkEventButton *event, gpointer data)
{
    Pane *pane = data;

    if (event->button == GDK_BUTTON_PRIMARY)
        pane->picking = FALSE;
    return TRUE;
}

/* Finds where in its image area the volume's picture is drawn: a square in
 * the middle, as wide as the ball the volume turns in. Returns FALSE where
 * the image area has no room for one. */
static gboolean solid_area(const Viewer *viewer, GdkRectangle *area)
{
    int width = gtk_widget_get_allocated_width(viewer->solid_canvas);
    int height = gtk_widget_get_allocated_height(viewer->solid_canvas);

    area->width = area->height = MIN(width, height) - 2 * SOLID_MARGIN;
    area->x = (width - area->width) / 2;
    area->y = (height - area->height) / 2;
    return area->width > 0;
}

/* Brings the picture of the volume up to date with the way it is turned and
 * with the brightness and contrast, for an area `size` screen pixels across. */
static void update_picture(Viewer *viewer, int size)
{
    /* A picture that takes long is drawn with a fraction of the pixels
     * while the volume has to keep up with the pointer. */
    int coarse = viewer->hurried ? (int)ceil(sqrt(viewer->picture_ms / HURRY_MS)) : 1;
    Picture wanted = { viewer->turn, viewer->brightness, viewer->contrast, 0, CLAMP(coarse, 1, COARSEST) };
    guint8 lut[256];
    gint64 began;

    wanted.size = MAX(size / wanted.coarse, 1);
    if (viewer->picture != NULL && memcmp(&wanted, &viewer->shown, sizeof wanted) == 0)
        return;

    if (viewer->picture == NULL || wanted.size != viewer->shown.size) {
        if (viewer->picture != NULL)
            cairo_surface_destroy(viewer->picture);
        viewer->picture = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, wanted.size, wanted.size);
    }
    volume_tone_lut(viewer->vol, viewer->brightness, viewer->contrast, lut);
    cairo_surface_flush(viewer->picture);
    began = g_get_monotonic_time();
    solid_render(viewer->solid, &viewer->turn, lut, wanted.size / solid_diameter(viewer->vol), wanted.coarse == 1,
                 (guint32 *)cairo_image_surface_get_data(viewer->picture),
                 cairo_image_surface_get_stride(viewer->picture), wanted.size, wanted.size);
    if (wanted.coarse == 1)
        viewer->picture_ms = (g_get_monotonic_time() - began) / 1000.0;
    cairo_surface_mark_dirty(viewer->picture);
    viewer->shown = wanted;
}

/* Draws the edges of the volume that are in front of the shapes or behind
 * them, as `behind` says. The three edges that meet at the corner nearest
 * the viewer would cross in front of the shapes, and are never drawn: the
 * volume is seen as a box with its near sides off. */
static void draw_edges(cairo_t *cr, const Viewer *viewer, const GdkRectangle *area, gboolean behind)
{
    const Volume *vol = viewer->vol;
    const int voxels[3] = { vol->nx, vol->ny, vol->nz };
    const double scale = area->width / solid_diameter(vol);

    for (int axis = 0; axis < 3; axis++) {
        const int b = (axis + 1) % 3, c = (axis + 2) % 3;

        /* The edges along `axis` are where a side across `b` meets one
         * across `c`. A side faces the viewer when the way out of it does. */
        for (int corner = 0; corner < 4; corner++) {
            const int far_b = corner & 1, far_c = corner >> 1;
            const gboolean b_faces = (far_b ? viewer->turn.out[b] : -viewer->turn.out[b]) > 0;
            const gboolean c_faces = (far_c ? viewer->turn.out[c] : -viewer->turn.out[c]) > 0;
            double end[3] = { 0, 0, 0 }, x, y, depth;

            if ((b_faces && c_faces) || (!b_faces && !c_faces) != behind)
                continue;
            end[b] = far_b ? voxels[b] : 0;
            end[c] = far_c ? voxels[c] : 0;
            turn_project(&viewer->turn, vol, end, &x, &y, &depth);
            cairo_move_to(cr, area->x + area->width / 2.0 + x * scale, area->y + area->height / 2.0 + y * scale);
            end[axis] = voxels[axis];
            turn_project(&viewer->turn, vol, end, &x, &y, &depth);
            cairo_line_to(cr, area->x + area->width / 2.0 + x * scale, area->y + area->height / 2.0 + y * scale);
        }
    }
    cairo_stroke(cr);
}

/* Draws the three arms that point along x, y and z, in the bottom left
 * corner of an image area of the given height. */
static void draw_axes(cairo_t *cr, const Viewer *viewer, int height)
{
    static const char *const letters[3] = { "x", "y", "z" };
    const Turn *turn = &viewer->turn;
    const double x = SOLID_MARGIN + AXIS_ARM + AXIS_FONT_SIZE, y = height - x;
    int order[3] = { 0, 1, 2 };

    /* The arm that points furthest away first, so that the nearer ones lie
     * over it. */
    for (int i = 0; i < 2; i++)
        for (int j = 0; j < 2 - i; j++)
            if (turn->out[order[j]] > turn->out[order[j + 1]]) {
                int later = order[j];

                order[j] = order[j + 1];
                order[j + 1] = later;
            }

    cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, AXIS_FONT_SIZE);
    for (int i = 0; i < 3; i++) {
        const int axis = order[i];
        const double across = turn->right[axis], down = -turn->up[axis];
        cairo_text_extents_t extents;

        cairo_move_to(cr, x, y);
        cairo_line_to(cr, x + across * AXIS_ARM, y + down * AXIS_ARM);
        cairo_stroke(cr);
        /* The letter's middle is a little past the arm's end. */
        cairo_text_extents(cr, letters[axis], &extents);
        cairo_move_to(cr, x + across * (AXIS_ARM + AXIS_FONT_SIZE * 0.7) - extents.x_bearing - extents.width / 2,
                      y + down * (AXIS_ARM + AXIS_FONT_SIZE * 0.7) - extents.y_bearing - extents.height / 2);
        cairo_show_text(cr, letters[axis]);
    }
}

static gboolean on_draw_solid(GtkWidget *widget, cairo_t *cr, gpointer data)
{
    Viewer *viewer = data;
    GdkRectangle area;

    cairo_set_source_rgb(cr, 0, 0, 0);
    cairo_paint(cr);
    if (!solid_area(viewer, &area))
        return TRUE;

    cairo_set_line_width(cr, 1);
    cairo_set_source_rgb(cr, FAR_EDGE_GREY, FAR_EDGE_GREY, FAR_EDGE_GREY);
    draw_edges(cr, viewer, &area, TRUE);

    /* The picture has a pixel for every pixel of the screen, which on some
     * displays is several to a pixel of the window. */
    update_picture(viewer, area.width * gtk_widget_get_scale_factor(widget));
    cairo_save(cr);
    cairo_translate(cr, area.x, area.y);
    cairo_scale(cr, (double)area.width / viewer->shown.size, (double)area.height / viewer->shown.size);
    cairo_set_source_surface(cr, viewer->picture, 0, 0);
    /* A coarse picture is drawn larger without its pixels showing. */
    cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BILINEAR);
    cairo_paint(cr);
    cairo_restore(cr);

    cairo_set_source_rgb(cr, OUTLINE_GREY, OUTLINE_GREY, OUTLINE_GREY);
    draw_edges(cr, viewer, &area, FALSE);
    cairo_set_source_rgb(cr, AXIS_GREY, AXIS_GREY, AXIS_GREY);
    draw_axes(cr, viewer, gtk_widget_get_allocated_height(widget));
    return TRUE;
}

/* The volume has stopped following the pointer, and can be drawn whole. */
static void settle(Viewer *viewer)
{
    if (viewer->settle_timer != 0) {
        g_source_remove(viewer->settle_timer);
        viewer->settle_timer = 0;
    }
    viewer->hurried = FALSE;
    gtk_widget_queue_draw(viewer->solid_canvas);
}

static gboolean on_settle_timer(gpointer data)
{
    Viewer *viewer = data;

    viewer->settle_timer = 0;
    settle(viewer);
    return G_SOURCE_REMOVE;
}

/* Puts the volume back the way it was turned when the window opened. A drag
 * that is still going on turns it on from there. */
static void turn_back(Viewer *viewer)
{
    turn_reset(&viewer->turn);
    settle(viewer);
}

/* Shows the hand that the pointer is over the 3D view, open or closed. */
static void set_solid_cursor(Viewer *viewer, const char *name)
{
    GdkWindow *window = gtk_widget_get_window(viewer->solid_canvas);
    GdkCursor *cursor;

    if (window == NULL)
        return;
    /* Not every cursor theme has the hands; the pointer then stays as it
     * is. */
    cursor = gdk_cursor_new_from_name(gdk_window_get_display(window), name);
    gdk_window_set_cursor(window, cursor);
    g_clear_object(&cursor);
}

static void on_solid_realized(GtkWidget *widget, gpointer data)
{
    set_solid_cursor(data, "grab");
}

static gboolean on_solid_button_press(GtkWidget *widget, GdkEventButton *event, gpointer data)
{
    Viewer *viewer = data;

    forget_failure(viewer);
    if (event->button != GDK_BUTTON_PRIMARY)
        return FALSE;
    /* A double click sends its second press again as an event of its own,
     * which does nothing: only T turns the volume back. */
    if (event->type == GDK_BUTTON_PRESS) {
        viewer->turning = TRUE;
        viewer->turn_x = event->x;
        viewer->turn_y = event->y;
        set_solid_cursor(viewer, "grabbing");
    }
    return TRUE;
}

/* With the button down the volume turns with the pointer, wherever the
 * pointer goes, by DRAG_TURN degrees for every width of the view that the
 * pointer moves. */
static gboolean on_solid_motion(GtkWidget *widget, GdkEventMotion *event, gpointer data)
{
    Viewer *viewer = data;
    GdkRectangle area;
    double per_pixel;

    if (!viewer->turning || !(event->state & GDK_BUTTON1_MASK) || !solid_area(viewer, &area))
        return TRUE;
    per_pixel = DRAG_TURN * G_PI / 180.0 / area.width;
    turn_drag(&viewer->turn, (event->x - viewer->turn_x) * per_pixel, (event->y - viewer->turn_y) * per_pixel);
    viewer->turn_x = event->x;
    viewer->turn_y = event->y;

    viewer->hurried = TRUE;
    if (viewer->settle_timer != 0)
        g_source_remove(viewer->settle_timer);
    viewer->settle_timer = g_timeout_add(SETTLE_MS, on_settle_timer, viewer);
    gtk_widget_queue_draw(widget);
    return TRUE;
}

static gboolean on_solid_button_release(GtkWidget *widget, GdkEventButton *event, gpointer data)
{
    Viewer *viewer = data;

    if (event->button == GDK_BUTTON_PRIMARY && viewer->turning) {
        viewer->turning = FALSE;
        set_solid_cursor(viewer, "grab");
        settle(viewer);
    }
    return TRUE;
}

/* Ends a drag in a slice or in the 3D view whose button is still down. */
static void end_drags(Viewer *viewer)
{
    for (int view = 0; view < VIEW_COUNT; view++)
        viewer->panes[view].picking = FALSE;
    if (viewer->turning) {
        viewer->turning = FALSE;
        set_solid_cursor(viewer, "grab");
    }
    settle(viewer);
}

/* Shows `vol`, which was loaded from `path`, in place of the volume the
 * viewer has, and takes it over. It is shown the way a volume is when the
 * viewer starts, with nothing kept from the volume before it: both slice
 * views on their middle slices, no crosshair, neutral brightness and
 * contrast, and the 3D view turned the way it opens. The window stays the
 * size it is. */
static void show_volume(Viewer *viewer, Volume *vol, const char *path)
{
    release_held_key(viewer);
    end_drags(viewer);

    /* The 3D view's workings refer to their volume. */
    solid_free(viewer->solid);
    volume_free(viewer->vol);
    viewer->vol = vol;
    viewer->solid = solid_new(vol);
    turn_reset(&viewer->turn);
    /* The picture is of the volume before, and so is the time it took. */
    g_clear_pointer(&viewer->picture, cairo_surface_destroy);
    viewer->picture_ms = 0;

    g_free(viewer->path);
    g_free(viewer->name);
    viewer->path = g_strdup(path);
    viewer->name = g_path_get_basename(path);
    viewer->brightness = viewer->contrast = 0;

    for (int view = 0; view < VIEW_COUNT; view++) {
        Pane *pane = &viewer->panes[view];
        int columns, rows;

        pane->index = volume_view_slices(vol, pane->view) / 2;
        pane->cross_slice = -1;
        pane->scroll_pending = 0;
        volume_view_size(vol, pane->view, &columns, &rows);
        g_clear_pointer(&pane->slice, cairo_surface_destroy);
        pane->slice = cairo_image_surface_create(CAIRO_FORMAT_RGB24, columns, rows);
    }
    /* A slider says when its range moves its handle. By then both views are
     * on slices that the volume has. */
    for (int view = 0; view < VIEW_COUNT; view++) {
        const Pane *pane = &viewer->panes[view];

        gtk_adjustment_configure(gtk_range_get_adjustment(GTK_RANGE(pane->slider)), pane->index + 1, 1,
                                 volume_view_slices(vol, pane->view), 1, 1, 0);
    }
    refresh(viewer);
}

/* The viewer keeps the folder a volume was last picked from, in the file
 * picker or by a drop, in this file from one run to the next. */
static char *folder_note_path(void)
{
    return g_build_filename(g_get_user_state_dir(), "volume-viewer", "last-folder", NULL);
}

/* Takes `path` for the file a volume was last picked by. Where the note
 * cannot be written, the folder is still known for as long as this run. */
static void remember_folder(Viewer *viewer, const char *path)
{
    g_autoptr(GFile) file = g_file_new_for_path(path);
    g_autoptr(GFile) folder = g_file_get_parent(file);
    g_autofree char *folder_path = folder != NULL ? g_file_get_path(folder) : NULL;
    g_autofree char *note = folder_note_path();
    g_autofree char *note_folder = g_path_get_dirname(note);

    if (folder_path == NULL)
        return;
    g_set_object(&viewer->folder, folder);
    if (g_mkdir_with_parents(note_folder, 0700) == 0)
        g_file_set_contents(note, folder_path, -1, NULL);
}

/* Gives the folder the file picker opens in: the one a volume was last
 * picked from, in this run or an earlier one, or with none picked yet the
 * folder of the volume on screen. */
static GFile *picker_folder(Viewer *viewer)
{
    g_autofree char *note = folder_note_path();
    g_autofree char *folder_path = NULL;
    g_autoptr(GFile) file = NULL;

    if (viewer->folder == NULL && g_file_get_contents(note, &folder_path, NULL, NULL) &&
        g_path_is_absolute(folder_path))
        viewer->folder = g_file_new_for_path(folder_path);
    if (viewer->folder != NULL)
        return g_object_ref(viewer->folder);
    file = g_file_new_for_path(viewer->path);
    return g_file_get_parent(file);
}

/* Says with the pointer over `window`, the viewer's or the file picker's,
 * whether to wait. Nothing else on screen changes while a volume is read,
 * and a large one takes seconds. */
static void set_waiting(Viewer *viewer, GtkWidget *window, gboolean waiting)
{
    GdkDisplay *display = gtk_widget_get_display(window);
    GdkCursor *cursor = waiting ? gdk_cursor_new_from_name(display, "wait") : NULL;

    gdk_window_set_cursor(gtk_widget_get_window(window), cursor);
    g_clear_object(&cursor);
    /* The 3D view has a pointer of its own. */
    if (window == viewer->window)
        set_solid_cursor(viewer, waiting ? "wait" : "grab");
    /* The display hears of it now, not after the volume is read. */
    gdk_display_flush(display);
}

/* Shows the volume in the file at `path` in place of the one on screen,
 * with the pointer over `window` saying to wait meanwhile. A file that
 * cannot be shown leaves the volume on screen as it is, and the status line
 * says why. */
static void open_volume(Viewer *viewer, const char *path, GtkWidget *window)
{
    g_autoptr(GError) error = NULL;
    Volume *vol;

    g_clear_pointer(&viewer->failure, g_free);
    set_waiting(viewer, window, TRUE);
    vol = volume_load(path, &error);
    if (vol != NULL) {
        show_volume(viewer, vol, path);
    } else {
        g_autofree char *name = g_path_get_basename(path);

        viewer->failure = g_strdup_printf("Cannot open “%s”: %s", name, error->message);
        refresh(viewer);
    }
    set_waiting(viewer, window, FALSE);
}

/* The file picker has a file, or was closed without one. Either way it
 * closes, once the volume in the file is up. The folder of a file that
 * cannot be shown is remembered as well: it was picked from. */
static void on_chooser_response(GtkDialog *chooser, int response, gpointer data)
{
    Viewer *viewer = data;
    g_autofree char *path = NULL;

    if (response == GTK_RESPONSE_ACCEPT)
        path = gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(chooser));
    if (path != NULL) {
        remember_folder(viewer, path);
        open_volume(viewer, path, GTK_WIDGET(chooser));
    }
    gtk_widget_destroy(GTK_WIDGET(chooser));
}

/* A file dragged over the window has been let go, and is asked for. */
static gboolean on_drag_drop(GtkWidget *widget, GdkDragContext *context, int x, int y, guint time, gpointer data)
{
    GdkAtom target = gtk_drag_dest_find_target(widget, context, NULL);

    if (target == GDK_NONE)
        return FALSE;
    gtk_drag_get_data(widget, context, target, time);
    return TRUE;
}

/* The file dropped on the window is opened as one chosen in the file picker
 * is, and the picker is closed if it is open. Of several files dropped
 * together, as the two of one volume may be, the first is opened. Its folder
 * is where the picker opens next, as that of a file picked there is. */
static void on_drag_data_received(GtkWidget *widget, GdkDragContext *context, int x, int y,
                                  GtkSelectionData *selection, guint info, guint time, gpointer data)
{
    Viewer *viewer = data;
    g_auto(GStrv) uris = gtk_selection_data_get_uris(selection);
    g_autoptr(GFile) file = uris != NULL && uris[0] != NULL ? g_file_new_for_uri(uris[0]) : NULL;
    g_autofree char *path = file != NULL ? g_file_get_path(file) : NULL;

    /* The drag is over for the program the file came from, which is not
     * kept waiting while the volume is read. */
    gtk_drag_finish(context, file != NULL, FALSE, time);
    if (file == NULL)
        return;
    if (viewer->chooser != NULL)
        gtk_widget_destroy(viewer->chooser);
    if (path != NULL && !g_file_test(path, G_FILE_TEST_IS_DIR)) {
        remember_folder(viewer, path);
        open_volume(viewer, path, viewer->window);
    } else {
        g_autofree char *name = path != NULL ? g_path_get_basename(path) : g_strdup(uris[0]);

        g_free(viewer->failure);
        viewer->failure = g_strdup_printf("Cannot open “%s”: it is %s", name,
                                          path != NULL ? "a folder" : "not a file on this computer");
        refresh(viewer);
    }
}

/* Opens the file picker for another volume. */
static void choose_volume(Viewer *viewer)
{
    GtkFileChooser *chooser;
    GtkFileFilter *filter;
    g_autoptr(GFile) folder = NULL;

    if (viewer->chooser != NULL) {
        gtk_window_present(GTK_WINDOW(viewer->chooser));
        return;
    }
    /* The picker gets the release of whatever key or button is down now. */
    release_held_key(viewer);
    end_drags(viewer);

    viewer->chooser = gtk_file_chooser_dialog_new("Open a volume", GTK_WINDOW(viewer->window),
                                                  GTK_FILE_CHOOSER_ACTION_OPEN, "_Cancel", GTK_RESPONSE_CANCEL,
                                                  "_Open", GTK_RESPONSE_ACCEPT, NULL);
    chooser = GTK_FILE_CHOOSER(viewer->chooser);
    gtk_window_set_modal(GTK_WINDOW(viewer->chooser), TRUE);
    gtk_window_set_destroy_with_parent(GTK_WINDOW(viewer->chooser), TRUE);
    gtk_dialog_set_default_response(GTK_DIALOG(viewer->chooser), GTK_RESPONSE_ACCEPT);
    folder = picker_folder(viewer);
    if (folder != NULL)
        gtk_file_chooser_set_current_folder_file(chooser, folder, NULL);

    filter = gtk_file_filter_new();
    gtk_file_filter_set_name(filter, "Volumes (*.raw, *.json)");
    gtk_file_filter_add_pattern(filter, "*.raw");
    gtk_file_filter_add_pattern(filter, "*.json");
    gtk_file_chooser_add_filter(chooser, filter);
    /* A volume's own file can have any name, with its .json beside it. */
    filter = gtk_file_filter_new();
    gtk_file_filter_set_name(filter, "All files");
    gtk_file_filter_add_pattern(filter, "*");
    gtk_file_chooser_add_filter(chooser, filter);

    g_signal_connect(viewer->chooser, "response", G_CALLBACK(on_chooser_response), viewer);
    g_signal_connect(viewer->chooser, "destroy", G_CALLBACK(gtk_widget_destroyed), &viewer->chooser);
    gtk_widget_show(viewer->chooser);
}

/* The pointer has come over a view's image, slider or caption. */
static gboolean on_enter(GtkWidget *widget, GdkEventCrossing *event, gpointer data)
{
    set_active(data);
    return FALSE;
}

/* Draws the border of the view the keys step, over the window background
 * that the frame has there. */
static gboolean on_draw_border(GtkWidget *widget, cairo_t *cr, gpointer data)
{
    const Pane *pane = data;
    GdkRGBA colour = ACTIVE_COLOUR, highlight;
    int width = gtk_widget_get_allocated_width(widget);
    int height = gtk_widget_get_allocated_height(widget);

    if (pane != pane->viewer->active)
        return FALSE;
    if (gtk_style_context_lookup_color(gtk_widget_get_style_context(widget), "theme_selected_bg_color",
                                       &highlight))
        colour = highlight;
    gdk_cairo_set_source_rgba(cr, &colour);
    cairo_rectangle(cr, 0, 0, width, height);
    cairo_rectangle(cr, PANE_BORDER, PANE_BORDER, width - 2 * PANE_BORDER, height - 2 * PANE_BORDER);
    cairo_set_fill_rule(cr, CAIRO_FILL_RULE_EVEN_ODD);
    cairo_fill(cr);
    return FALSE;
}

/* Does what the key pressed is for. Returns FALSE for a key that is for
 * nothing. */
static gboolean act_on_key(Viewer *viewer, GdkEventKey *event)
{
    /* With Caps Lock on, the key is O. */
    if ((event->state & gtk_accelerator_get_default_mod_mask()) == GDK_CONTROL_MASK &&
        (event->keyval == GDK_KEY_o || event->keyval == GDK_KEY_O)) {
        choose_volume(viewer);
        return TRUE;
    }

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
    /* R leaves the 3D view turned as it is, and T leaves the brightness and
     * contrast: either is lost by mistake otherwise. */
    case GDK_KEY_t:
    case GDK_KEY_T:
        turn_back(viewer);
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
        show_slice(viewer->active, 0);
        return TRUE;
    case GDK_KEY_End:
        show_slice(viewer->active, volume_view_slices(viewer->vol, viewer->active->view) - 1);
        return TRUE;
    case GDK_KEY_q:
        gtk_widget_destroy(viewer->window);
        return TRUE;
    case GDK_KEY_Escape:
        /* Escape is also the key to be rid of a message, and where there
         * is one about a file that could not be shown, it does only that. */
        if (viewer->failure == NULL)
            gtk_widget_destroy(viewer->window);
        return TRUE;
    default:
        return FALSE;
    }
}

static gboolean on_key(GtkWidget *widget, GdkEventKey *event, gpointer data)
{
    Viewer *viewer = data;

    if (!act_on_key(viewer, event))
        return FALSE;
    /* Not the keys the file picker was left with: a held Return goes on
     * arriving here once the picker has closed. */
    forget_failure(viewer);
    return TRUE;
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
    Viewer *viewer = data;

    release_held_key(viewer);
    if (viewer->settle_timer != 0) {
        g_source_remove(viewer->settle_timer);
        viewer->settle_timer = 0;
    }
    /* The status line is gone, and nothing is to change it from here on. */
    g_clear_pointer(&viewer->failure, g_free);
    gtk_main_quit();
}

/* The wheel steps the slices of the view it is turned over. */
static gboolean on_scroll(GtkWidget *widget, GdkEventScroll *event, gpointer data)
{
    Pane *pane = data;
    int step = 0;

    if (event->direction == GDK_SCROLL_UP)
        step = 1;
    else if (event->direction == GDK_SCROLL_DOWN)
        step = -1;
    else if (gdk_event_is_scroll_stop_event((GdkEvent *)event))
        pane->scroll_pending = 0; /* each trackpad swipe starts afresh */
    else if (event->direction == GDK_SCROLL_SMOOTH)
        step = -scroll_notches(&pane->scroll_pending, event->delta_y);

    if (step != 0) {
        forget_failure(pane->viewer);
        show_slice(pane, pane->index + step);
    }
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

/* Makes one slice view's column of the window: its image area, with its
 * slider and its caption under it and the border around them. `strips` keeps
 * what is under the image areas of all the columns the same height. The
 * column has no slice to show until show_volume() gives it one. */
static GtkWidget *build_pane(Viewer *viewer, View view, GtkCssProvider *slider_css, GtkSizeGroup *strips)
{
    Pane *pane = &viewer->panes[view];
    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    GtkWidget *strip = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);

    pane->viewer = viewer;
    pane->view = view;

    /* The event box hears of the pointer coming over any part of the column,
     * and is what shows around it. The border is drawn after the box's own
     * background. */
    pane->frame = gtk_event_box_new();
    gtk_widget_add_events(pane->frame, GDK_ENTER_NOTIFY_MASK);
    g_signal_connect(pane->frame, "enter-notify-event", G_CALLBACK(on_enter), pane);
    g_signal_connect_after(pane->frame, "draw", G_CALLBACK(on_draw_border), pane);
    g_object_set(column, "margin", PANE_BORDER, NULL);
    gtk_container_add(GTK_CONTAINER(pane->frame), column);

    pane->canvas = gtk_drawing_area_new();
    gtk_widget_set_name(pane->canvas, view_ids[view]);
    gtk_widget_add_events(pane->canvas, GDK_SCROLL_MASK | GDK_SMOOTH_SCROLL_MASK | GDK_BUTTON_PRESS_MASK |
                                            GDK_BUTTON_RELEASE_MASK | GDK_BUTTON1_MOTION_MASK);
    g_signal_connect(pane->canvas, "draw", G_CALLBACK(on_draw), pane);
    g_signal_connect(pane->canvas, "size-allocate", G_CALLBACK(on_canvas_resized), viewer);
    g_signal_connect(pane->canvas, "scroll-event", G_CALLBACK(on_scroll), pane);
    g_signal_connect(pane->canvas, "button-press-event", G_CALLBACK(on_button_press), pane);
    g_signal_connect(pane->canvas, "motion-notify-event", G_CALLBACK(on_motion), pane);
    g_signal_connect(pane->canvas, "button-release-event", G_CALLBACK(on_button_release), pane);
    gtk_box_pack_start(GTK_BOX(column), pane->canvas, TRUE, TRUE, 0);
    gtk_size_group_add_widget(strips, strip);
    gtk_box_pack_start(GTK_BOX(column), strip, FALSE, FALSE, 0);

    pane->slider = gtk_scale_new(GTK_ORIENTATION_HORIZONTAL, gtk_adjustment_new(1, 1, 1, 1, 1, 0));
    gtk_scale_set_draw_value(GTK_SCALE(pane->slider), FALSE);
    gtk_range_set_round_digits(GTK_RANGE(pane->slider), 0);
    /* The slider is for the pointer. Were it to take the keyboard focus, it
     * would show a focus ring and act on keys the viewer leaves unused. */
    gtk_widget_set_can_focus(pane->slider, FALSE);
    gtk_style_context_add_provider(gtk_widget_get_style_context(pane->slider), GTK_STYLE_PROVIDER(slider_css),
                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_signal_connect(pane->slider, "value-changed", G_CALLBACK(on_slider_changed), pane);
    /* Scrolling over the slider counts notches the same way as over the
     * image, where the slider itself would move by fractions of a slice. */
    g_signal_connect(pane->slider, "scroll-event", G_CALLBACK(on_scroll), pane);
    gtk_box_pack_start(GTK_BOX(strip), pane->slider, FALSE, FALSE, 0);

    pane->caption = gtk_label_new(NULL);
    /* Otherwise the captions set the window's minimum width. */
    gtk_label_set_ellipsize(GTK_LABEL(pane->caption), PANGO_ELLIPSIZE_END);
    gtk_box_pack_start(GTK_BOX(strip), pane->caption, FALSE, FALSE, 0);

    return pane->frame;
}

/* Makes the 3D view's column of the window: its image area with its caption
 * under it, and as much room around them as the slice views' borders take. */
static GtkWidget *build_solid(Viewer *viewer, GtkSizeGroup *strips)
{
    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    GtkWidget *caption = gtk_label_new("3D (drag to turn, T to reset)");

    g_object_set(column, "margin", PANE_BORDER, NULL);

    viewer->solid_canvas = gtk_drawing_area_new();
    gtk_widget_set_name(viewer->solid_canvas, "solid");
    gtk_widget_add_events(viewer->solid_canvas,
                          GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_BUTTON1_MOTION_MASK);
    g_signal_connect(viewer->solid_canvas, "draw", G_CALLBACK(on_draw_solid), viewer);
    g_signal_connect(viewer->solid_canvas, "realize", G_CALLBACK(on_solid_realized), viewer);
    g_signal_connect(viewer->solid_canvas, "button-press-event", G_CALLBACK(on_solid_button_press), viewer);
    g_signal_connect(viewer->solid_canvas, "motion-notify-event", G_CALLBACK(on_solid_motion), viewer);
    g_signal_connect(viewer->solid_canvas, "button-release-event", G_CALLBACK(on_solid_button_release), viewer);
    gtk_box_pack_start(GTK_BOX(column), viewer->solid_canvas, TRUE, TRUE, 0);

    /* Otherwise the caption sets the window's minimum width. */
    gtk_label_set_ellipsize(GTK_LABEL(caption), PANGO_ELLIPSIZE_END);
    gtk_size_group_add_widget(strips, caption);
    gtk_box_pack_start(GTK_BOX(column), caption, FALSE, FALSE, 0);
    return column;
}

/* Gives the size of the screen less its panels and docks, or no limit where
 * the display does not say. */
static void screen_room(GtkWidget *window, int *width, int *height)
{
    GdkDisplay *display = gtk_widget_get_display(window);
    GdkMonitor *monitor = gdk_display_get_primary_monitor(display);
    GdkRectangle workarea;

    if (monitor == NULL)
        monitor = gdk_display_get_monitor(display, 0);
    if (monitor == NULL) {
        *width = *height = G_MAXINT;
        return;
    }
    gdk_monitor_get_workarea(monitor, &workarea);
    *width = workarea.width;
    *height = workarea.height;
}

int main(int argc, char **argv)
{
    Viewer viewer = { 0 };
    g_autofree char *path = NULL;
    g_autoptr(GError) error = NULL;
    Volume *vol;
    GtkWidget *box, *columns;
    GtkCssProvider *css;
    GtkSizeGroup *strips;
    int room_w, room_h, strip_height = 0, height;
    int shown[3], slice_w, slice_h, margin;

    if (!gtk_init_check(&argc, &argv)) {
        g_printerr("volume-viewer: cannot open a display (is DISPLAY or WAYLAND_DISPLAY set?)\n");
        return EXIT_FAILURE;
    }
    if (argc > 2) {
        g_printerr("usage: %s [volume.raw | volume.json]\n", argv[0]);
        return EXIT_FAILURE;
    }

    /* A click beside a slider's handle goes to the slice there. Desktops
     * can turn that off, and the click then moves one slice towards it. */
    g_object_set(gtk_settings_get_default(), "gtk-primary-button-warps-slider", TRUE, NULL);

    path = argc == 2 ? g_strdup(argv[1]) : default_volume_path();
    vol = volume_load(path, &error);
    if (vol == NULL) {
        g_printerr("volume-viewer: %s\n", error->message);
        return EXIT_FAILURE;
    }

    viewer.window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    g_signal_connect(viewer.window, "destroy", G_CALLBACK(on_destroy), &viewer);
    g_signal_connect(viewer.window, "key-press-event", G_CALLBACK(on_key), &viewer);
    g_signal_connect(viewer.window, "key-release-event", G_CALLBACK(on_key_release), &viewer);
    g_signal_connect(viewer.window, "focus-out-event", G_CALLBACK(on_focus_out), &viewer);
    /* A file dragged from another program can be dropped anywhere on the
     * window. It is only read, so a drag that would move it is not taken. */
    gtk_drag_dest_set(viewer.window, GTK_DEST_DEFAULT_MOTION | GTK_DEST_DEFAULT_HIGHLIGHT, NULL, 0, GDK_ACTION_COPY);
    gtk_drag_dest_add_uri_targets(viewer.window);
    g_signal_connect(viewer.window, "drag-drop", G_CALLBACK(on_drag_drop), &viewer);
    g_signal_connect(viewer.window, "drag-data-received", G_CALLBACK(on_drag_data_received), &viewer);

    box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(viewer.window), box);

    /* The two slice views and the 3D view share the window's width evenly. */
    columns = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_box_set_homogeneous(GTK_BOX(columns), TRUE);
    gtk_box_pack_start(GTK_BOX(box), columns, TRUE, TRUE, 0);

    /* Themes pad a slider to about three times the height of its handle. */
    css = gtk_css_provider_new();
    gtk_css_provider_load_from_data(css, "scale { padding-top: 6px; padding-bottom: 6px; }", -1, NULL);
    strips = gtk_size_group_new(GTK_SIZE_GROUP_VERTICAL);
    for (int place = 0; place < VIEW_COUNT; place++)
        gtk_box_pack_start(GTK_BOX(columns), build_pane(&viewer, view_order[place], css, strips), TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(columns), build_solid(&viewer, strips), TRUE, TRUE, 0);
    g_object_unref(strips);
    g_object_unref(css);
    viewer.active = &viewer.panes[VIEW_AXIAL];

    viewer.status = gtk_label_new(NULL);
    /* Otherwise the full status text sets the window's minimum width. */
    gtk_label_set_ellipsize(GTK_LABEL(viewer.status), PANGO_ELLIPSIZE_END);
    g_object_set(viewer.status, "margin", 6, NULL);
    css = gtk_css_provider_new();
    gtk_css_provider_load_from_data(css, FAILURE_CSS, -1, NULL);
    gtk_style_context_add_provider(gtk_widget_get_style_context(viewer.status), GTK_STYLE_PROVIDER(css),
                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(css);
    gtk_box_pack_start(GTK_BOX(box), viewer.status, FALSE, FALSE, 0);

    show_volume(&viewer, vol, path);
    gtk_widget_show_all(box);

    /* Under the image areas the sliders, the captions and the status line
     * keep their heights at every size of window. */
    gtk_widget_get_preferred_height(viewer.panes[VIEW_AXIAL].slider, NULL, &height);
    strip_height += height;
    gtk_widget_get_preferred_height(viewer.panes[VIEW_AXIAL].caption, NULL, &height);
    strip_height += height;
    gtk_widget_get_preferred_height(viewer.status, NULL, &height);
    strip_height += height;

    screen_room(viewer.window, &room_w, &room_h);
    slice_w = MIN(OPENING_SLICE, (room_w - FRAME_WIDTH) / COLUMNS - 2 * (PANE_BORDER + OPENING_MARGIN));
    slice_h = MIN(OPENING_SLICE, room_h - FRAME_HEIGHT - strip_height - 2 * (PANE_BORDER + OPENING_MARGIN));
    volume_fit(viewer.vol, MAX(slice_w, 1), MAX(slice_h, 1), shown);
    slice_w = shown[0];
    slice_h = MAX(shown[1], shown[2]);
    /* Slices of very few voxels would grow into the margin, so they get the
     * widest margin they leave alone. */
    for (margin = OPENING_MARGIN; margin > 0; margin--) {
        int larger[3];

        volume_fit(viewer.vol, slice_w + 2 * margin, slice_h + 2 * margin, larger);
        if (larger[0] == shown[0] && larger[1] == shown[1] && larger[2] == shown[2])
            break;
    }
    gtk_window_set_default_size(GTK_WINDOW(viewer.window), COLUMNS * (slice_w + 2 * (margin + PANE_BORDER)),
                                slice_h + 2 * (margin + PANE_BORDER) + strip_height);

    gtk_widget_show_all(viewer.window);
    gtk_main();

    for (int view = 0; view < VIEW_COUNT; view++)
        cairo_surface_destroy(viewer.panes[view].slice);
    if (viewer.picture != NULL)
        cairo_surface_destroy(viewer.picture);
    solid_free(viewer.solid);
    volume_free(viewer.vol);
    g_free(viewer.path);
    g_free(viewer.name);
    g_free(viewer.failure);
    g_clear_object(&viewer.folder);
    return EXIT_SUCCESS;
}
