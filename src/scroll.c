#include "scroll.h"

/* Parts such as ten tenths add up to a hair under one notch. */
#define ROUNDING 1e-6

int scroll_notches(double *pending, double delta)
{
    double total;
    int notches;

    if (delta * *pending < 0)
        *pending = 0;
    total = *pending + delta;
    notches = (int)(total + (total < 0 ? -ROUNDING : ROUNDING));
    *pending = total - notches;
    if (*pending > -ROUNDING && *pending < ROUNDING)
        *pending = 0;
    return notches;
}
