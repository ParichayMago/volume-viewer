#!/bin/bash
# Starts the viewer with no arguments on a private Xvfb display and checks
# that the window it opens already shows both shapes, then drives brightness,
# contrast, resizing and slice stepping.
set -euo pipefail

viewer=$(realpath "${1:-build/volume-viewer}")
cd "$(dirname "$0")/.."

work=$(mktemp -d)
xvfb_pid=
viewer_pid=
cleanup() {
    [ -n "$viewer_pid" ] && kill "$viewer_pid" 2>/dev/null
    [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT

Xvfb -displayfd 3 -screen 0 1024x768x24 -nolisten tcp 3>"$work/display" 2>/dev/null &
xvfb_pid=$!
for _ in $(seq 50); do
    [ -s "$work/display" ] && break
    sleep 0.1
done
export DISPLAY=":$(cat "$work/display")"
unset WAYLAND_DISPLAY

"$viewer" &
viewer_pid=$!

window=$(timeout 15 xdotool search --sync --onlyvisible --name 'phantom.raw' | head -n 1)
[ -n "$window" ] || { echo "FAIL: no viewer window appeared"; exit 1; }

expect_title() {
    local title
    for _ in $(seq 30); do
        title=$(xdotool getwindowname "$window")
        [ "$title" = "$1" ] && return 0
        sleep 0.1
    done
    echo "FAIL: window title is '$title', expected '$1'"
    exit 1
}

# Prints how many black, mid-grey, white and other pixels a screenshot of the
# window has, then the width and height of the area the grey pixels span, then
# how many of the other pixels lie in the slice, above the status line.
count_greys() {
    sleep 0.5
    scrot --overwrite --window "$window" "$work/shot.png"
    python3 - "$work/shot.png" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
grey = (130, 130, 130)
counts = {(0, 0, 0): 0, grey: 0, (255, 255, 255): 0}
other = 0
in_slice = None
grey_xs, grey_ys = set(), set()
for y in range(pixbuf.get_height()):
    row = data[y * stride : y * stride + pixbuf.get_width() * channels]
    # The slice's left column is always one of its three greys; the status
    # line starts at the first row where it is not.
    if in_slice is None and tuple(row[:3]) not in counts:
        in_slice = other
    for x in range(0, len(row), channels):
        rgb = tuple(row[x : x + 3])
        if rgb in counts:
            counts[rgb] += 1
            if rgb == grey:
                grey_xs.add(x // channels)
                grey_ys.add(y)
        else:
            other += 1
print(*counts.values(), other, len(grey_xs), len(grey_ys), other if in_slice is None else in_slice)
EOF
}

# Scaling must not smooth: every pixel of the slice is exactly one of the
# three voxel greys, with no blended shades along the voxel edges.
expect_hard_edges() {
    [ "$1" -eq 0 ] || { echo "FAIL: $1 pixels of the slice are blended shades, voxel edges are smoothed"; exit 1; }
}

# Prints the grey shown for the background, the box and the sphere, sampled
# inside each at the opening window size (16 pixels per voxel).
sample_shapes() {
    sleep 0.5
    scrot --overwrite --window "$window" "$work/shot.png"
    python3 - "$work/shot.png" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
greys = []
for x, y in ((40, 40), (456, 312), (216, 280)):
    r, g, b = data[y * stride + x * channels : y * stride + x * channels + 3]
    assert r == g == b, f"pixel at {x},{y} is not grey: {r},{g},{b}"
    greys.append(r)
print(*greys)
EOF
}

# Background, box and sphere must each differ by at least 32 grey levels.
expect_distinct() {
    local what=$1 background=$2 box=$3 sphere=$4
    echo "$what: background $background, box $box, sphere $sphere"
    [ $((box - background)) -ge 32 ] && [ $((sphere - box)) -ge 32 ] ||
        { echo "FAIL: shapes are not clearly distinct at $what"; exit 1; }
}

# The slice must cover everything except the status line under it.
expect_filled() {
    local width=$1 other=$2
    [ "$other" -lt $((width * 60)) ] ||
        { echo "FAIL: $other pixels of the window are not covered by the slice"; exit 1; }
}

resize() {
    xdotool windowsize --sync "$window" "$1" "$2"
}

expect_title 'phantom.raw - slice 21 of 40'
read -r black grey white other box_w box_h blended < <(count_greys)
echo "opening slice: $black black, $grey grey (box), $white white (sphere) pixels"
[ "$black" -gt 100000 ] || { echo "FAIL: slice background is not visible"; exit 1; }
# The image area opens square at 16 pixels per voxel, so nothing is cropped:
# the box section is 7 x 13 voxels and the sphere section 197.
[ "$grey" -eq $((7 * 13 * 256)) ] || { echo "FAIL: the box is not fully visible on the opening slice"; exit 1; }
[ "$white" -eq $((197 * 256)) ] || { echo "FAIL: the sphere is not fully visible on the opening slice"; exit 1; }
expect_filled 640 "$other"
expect_hard_edges "$blended"

# Without a window manager, keys go to the window under the pointer.
xdotool mousemove --window "$window" 100 100

# Brightness on Left/Right and contrast on Shift+Left/Right, each held well
# past its limit, in all four combinations of extremes.
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: neutral greys are $background $box $sphere, expected 0 130 255"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 Right
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest" "$background" "$box" "$sphere"
[ "$background" -gt 100 ] && [ "$box" -gt 170 ] || { echo "FAIL: Right did not brighten the slice"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 shift+Right
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest, most contrast" "$background" "$box" "$sphere"
[ "$box" -gt 200 ] || { echo "FAIL: Shift+Right did not raise the contrast"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 shift+Left
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest, least contrast" "$background" "$box" "$sphere"
[ $((sphere - background)) -lt 100 ] || { echo "FAIL: Shift+Left did not lower the contrast"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 Left
read -r background box sphere < <(sample_shapes)
expect_distinct "darkest, least contrast" "$background" "$box" "$sphere"
[ "$sphere" -lt 150 ] || { echo "FAIL: Left did not darken the slice"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 shift+Right
read -r background box sphere < <(sample_shapes)
expect_distinct "darkest, most contrast" "$background" "$box" "$sphere"

# None of that may have moved the slice.
expect_title 'phantom.raw - slice 21 of 40'
xdotool key r
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: R did not reset the greys, got $background $box $sphere"; exit 1; }

# Wide window: 22.5 pixels per voxel, set by the width. The slice's top and
# bottom are cropped, but the box still fits and must keep its 7:13 shape.
resize 900 500
read -r black grey white other box_w box_h blended < <(count_greys)
echo "900x500: box spans ${box_w}x${box_h} pixels, $other pixels outside the slice, $blended blended"
expect_filled 900 "$other"
expect_hard_edges "$blended"
[ "$box_w" -ge 157 ] && [ "$box_w" -le 158 ] && [ "$box_h" -ge 292 ] && [ "$box_h" -le 293 ] ||
    { echo "FAIL: box should span about 157.5 x 292.5 pixels, got ${box_w}x${box_h}"; exit 1; }

# Tall window: the height sets the scale and the sides are cropped.
resize 400 700
read -r black grey white other box_w box_h blended < <(count_greys)
echo "400x700: box spans ${box_w}x${box_h} pixels, $other pixels outside the slice, $blended blended"
expect_filled 400 "$other"
expect_hard_edges "$blended"
[ "$other" -gt 0 ] || { echo "FAIL: the status line is missing in a narrow window"; exit 1; }
[ "$box_h" -gt 200 ] || { echo "FAIL: slice does not fill the height of a tall window"; exit 1; }

resize 640 680

xdotool key Up Up Up Up
expect_title 'phantom.raw - slice 25 of 40'
read -r black grey white other box_w box_h blended < <(count_greys)
echo "four slices up: $black black, $grey grey (box), $white white (sphere) pixels"
[ "$grey" -lt 1000 ] || { echo "FAIL: the box should have ended by slice 25"; exit 1; }
[ "$white" -gt 10000 ] || { echo "FAIL: the sphere should still be visible on slice 25"; exit 1; }

xdotool key Down
expect_title 'phantom.raw - slice 24 of 40'

xdotool click 5 # one notch of scroll wheel down
expect_title 'phantom.raw - slice 23 of 40'
xdotool click 4
expect_title 'phantom.raw - slice 24 of 40'

xdotool key q
for _ in $(seq 30); do
    kill -0 "$viewer_pid" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$viewer_pid" 2>/dev/null; then
    echo "FAIL: viewer did not quit on 'q'"
    exit 1
fi
viewer_pid=

echo "PASS: window test"
