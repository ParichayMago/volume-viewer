/* GTK module for the window test. Xvfb has no device that scrolls in
 * fractions of a notch, so on SIGUSR1 this gives the viewer's image area the
 * scroll events listed in the file $SCROLL_INJECT_FILE, then removes the
 * file. Each word in it is a vertical scroll distance, or `stop` for the
 * fingers leaving a trackpad. */
#include <glib-unix.h>
#include <glib/gstdio.h>
#include <gtk/gtk.h>

static void find_drawing_area(GtkWidget *widget, gpointer data)
{
    GtkWidget **found = data;

    if (GTK_IS_DRAWING_AREA(widget))
        *found = widget;
    else if (GTK_IS_CONTAINER(widget))
        gtk_container_foreach(GTK_CONTAINER(widget), find_drawing_area, data);
}

static void send_scroll(GtkWidget *canvas, double delta_y, gboolean is_stop)
{
    GdkEvent *event = gdk_event_new(GDK_SCROLL);
    GdkSeat *seat = gdk_display_get_default_seat(gtk_widget_get_display(canvas));

    event->scroll.window = g_object_ref(gtk_widget_get_window(canvas));
    event->scroll.direction = GDK_SCROLL_SMOOTH;
    event->scroll.delta_y = delta_y;
    event->scroll.is_stop = is_stop;
    gdk_event_set_device(event, gdk_seat_get_pointer(seat));
    gtk_main_do_event(event);
    gdk_event_free(event);
}

static gboolean on_signal(gpointer data)
{
    const char *path = g_getenv("SCROLL_INJECT_FILE");
    GList *toplevels = gtk_window_list_toplevels();
    GtkWidget *canvas = NULL;
    g_autofree char *text = NULL;

    g_list_foreach(toplevels, (GFunc)find_drawing_area, &canvas);
    g_list_free(toplevels);

    if (canvas != NULL && path != NULL && g_file_get_contents(path, &text, NULL, NULL)) {
        g_auto(GStrv) words = g_strsplit_set(text, " \n", -1);

        for (int i = 0; words[i] != NULL; i++) {
            if (g_str_equal(words[i], "stop"))
                send_scroll(canvas, 0, TRUE);
            else if (*words[i] != '\0')
                send_scroll(canvas, g_ascii_strtod(words[i], NULL), FALSE);
        }
        g_remove(path);
    }
    return G_SOURCE_CONTINUE;
}

G_MODULE_EXPORT void gtk_module_init(gint *argc, gchar ***argv)
{
    g_unix_signal_add(SIGUSR1, on_signal, NULL);
}
