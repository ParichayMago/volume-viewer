/* Saves what a window shows on the screen as a PNG, for the window test:
 *
 *     screenshot WINDOW-ID FILE.png
 *
 * It uses GDK, which the viewer needs anyway, so that the test does not
 * depend on a screenshot tool being installed. */
#include <gdk/gdkx.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    g_autoptr(GError) error = NULL;
    GdkWindow *window;
    GdkPixbuf *pixbuf;

    if (argc != 3) {
        g_printerr("usage: %s window-id file.png\n", argv[0]);
        return EXIT_FAILURE;
    }
    /* A window ID belongs to an X display, whatever else is running. */
    gdk_set_allowed_backends("x11");
    if (!gdk_init_check(&argc, &argv)) {
        g_printerr("screenshot: cannot open the X display (is DISPLAY set?)\n");
        return EXIT_FAILURE;
    }

    window = gdk_x11_window_foreign_new_for_display(gdk_display_get_default(), strtoul(argv[1], NULL, 0));
    if (window == NULL) {
        g_printerr("screenshot: there is no window %s\n", argv[1]);
        return EXIT_FAILURE;
    }
    pixbuf = gdk_pixbuf_get_from_window(window, 0, 0, gdk_window_get_width(window), gdk_window_get_height(window));
    if (pixbuf == NULL) {
        g_printerr("screenshot: cannot read window %s\n", argv[1]);
        return EXIT_FAILURE;
    }
    if (!gdk_pixbuf_save(pixbuf, argv[2], "png", &error, NULL)) {
        g_printerr("screenshot: %s\n", error->message);
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
