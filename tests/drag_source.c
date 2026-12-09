/* Offers files to drag, for the window test:
 *
 *     drag_source X Y FILE...
 *
 * It shows a small window at X, Y on the screen. A drag from that window
 * with the left button carries the files given, as a drag from a file
 * manager does. A FILE can be a URI as well. */
#include <gtk/gtk.h>
#include <stdlib.h>

static void on_drag_data_get(GtkWidget *widget, GdkDragContext *context, GtkSelectionData *selection, guint info,
                             guint time, gpointer data)
{
    gtk_selection_data_set_uris(selection, data);
}

int main(int argc, char **argv)
{
    GPtrArray *uris = g_ptr_array_new();
    GtkWidget *window, *box;

    if (!gtk_init_check(&argc, &argv)) {
        g_printerr("drag_source: cannot open a display (is DISPLAY set?)\n");
        return EXIT_FAILURE;
    }
    if (argc < 4) {
        g_printerr("usage: %s x y file...\n", argv[0]);
        return EXIT_FAILURE;
    }
    for (int i = 3; i < argc; i++) {
        g_autoptr(GFile) file = g_file_new_for_commandline_arg(argv[i]);

        g_ptr_array_add(uris, g_file_get_uri(file));
    }
    g_ptr_array_add(uris, NULL);

    window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(window), "drag source");
    gtk_window_set_default_size(GTK_WINDOW(window), 120, 80);
    gtk_window_move(GTK_WINDOW(window), atoi(argv[1]), atoi(argv[2]));
    g_signal_connect(window, "destroy", G_CALLBACK(gtk_main_quit), NULL);

    /* A window of its own hears of the button going down. */
    box = gtk_event_box_new();
    gtk_drag_source_set(box, GDK_BUTTON1_MASK, NULL, 0, GDK_ACTION_COPY);
    gtk_drag_source_add_uri_targets(box);
    g_signal_connect(box, "drag-data-get", G_CALLBACK(on_drag_data_get), uris->pdata);
    gtk_container_add(GTK_CONTAINER(window), box);

    gtk_widget_show_all(window);
    gtk_main();
    return EXIT_SUCCESS;
}
