#ifndef SCROLL_H
#define SCROLL_H

/* Wheels and trackpads report scrolling as distances in which 1 is one notch
 * of a wheel. A notch can arrive whole, in several smaller parts, or within a
 * longer distance. This adds `delta` to `*pending`, the distance scrolled so
 * far that no notch has used, and returns the whole notches that makes,
 * negative when scrolling the negative way; the rest stays in `*pending`.
 * Turning round drops what was pending the other way. */
int scroll_notches(double *pending, double delta);

#endif
