#!/bin/bash
# Starts the viewer with no arguments on a private Xvfb display and checks
# that the window it opens already shows both shapes, then drives brightness,
# contrast, resizing, slice stepping, trackpad scrolling, the slice slider and
# held slice keys.
set -euo pipefail

viewer=$(realpath "${1:-build/volume-viewer}")
scroll_inject=$(realpath "${2:-build/scroll_inject.so}")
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

# Some desktops turn off the GTK setting that makes a click beside a slider's
# handle go to that place. The viewer runs with it off, the harder case: its
# slice slider has to go there all the same.
mkdir -p "$work/config/gtk-3.0"
printf '[Settings]\ngtk-primary-button-warps-slider = false\n' >"$work/config/gtk-3.0/settings.ini"

XDG_CONFIG_HOME=$work/config GTK_MODULES=$scroll_inject SCROLL_INJECT_FILE=$work/scroll "$viewer" &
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

# Prints the number of the slice the window title names.
slice_number() {
    xdotool getwindowname "$window" | sed -E 's/.* slice ([0-9]+) of .*/\1/'
}

# Keeps a key down for the given number of seconds.
hold_key() {
    xdotool keydown "$1"
    sleep "$2"
    xdotool keyup "$1"
    sleep 0.2
}

# Stepping must end with the hold, short of the volume's first and last slice.
expect_stopped() {
    local before
    before=$(slice_number)
    sleep 0.5
    [ "$before" -gt 1 ] && [ "$before" -lt 40 ] && [ "$(slice_number)" -eq "$before" ] ||
        { echo "FAIL: stepping went on $1, from slice $before to $(slice_number)"; exit 1; }
}

# Scrolls the image by the given distances, in notches and negative for up,
# as a wheel or trackpad that reports fractions of a notch would; `stop` is
# the fingers leaving a trackpad. See scroll_inject.c.
scroll_smooth() {
    echo "$*" >"$work/scroll"
    kill -USR1 "$viewer_pid"
    for _ in $(seq 30); do
        [ -e "$work/scroll" ] || break
        sleep 0.1
    done
    [ ! -e "$work/scroll" ] || { echo "FAIL: the viewer did not take the scroll events '$*'"; exit 1; }
    sleep 0.1
}

# Finds the slice slider in a screenshot of the window, in the strip between
# the slice and the status line. Prints the height its track is at, the track's
# left and right ends, and where along it the handle is.
slider_state() {
    sleep 0.5
    scrot --overwrite --window "$window" "$work/shot.png"
    python3 - "$work/shot.png" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
width, height = pixbuf.get_width(), pixbuf.get_height()

def pixel(x, y):
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

# The slice's left column is one of its three greys; under it the column has
# the window's own background colour.
top = next(y for y in range(height) if pixel(0, y) not in ((0, 0, 0), (130, 130, 130), (255, 255, 255)))
background = pixel(0, top)

def drawn(x, y):
    return sum(abs(a - b) for a, b in zip(pixel(x, y), background)) > 12

# The track is the only thing under the slice drawn across most of the width.
track = [y for y in range(top, min(top + 60, height)) if sum(drawn(x, y) for x in range(width)) > width * 0.8]
if not track:
    sys.exit("no slider track under the slice")
middle = (track[0] + track[-1]) // 2
xs = [x for x in range(width) if drawn(x, middle)]
# The handle is where the slider is drawn tallest.
rows = range(top, min(2 * middle - top + 1, height))
tall = [sum(drawn(x, y) for y in rows) for x in range(width)]
handle = [x for x in range(width) if tall[x] >= max(tall) * 0.8]
print(middle, xs[0], xs[-1], (handle[0] + handle[-1]) // 2)
EOF
}

# The handle must be at the given percentage of the way along the track,
# give or take 4.
expect_handle() {
    local what=$1 percent=$2 y left right handle at
    read -r y left right handle < <(slider_state)
    at=$(((handle - left) * 100 / (right - left)))
    [ "$at" -ge $((percent - 4)) ] && [ "$at" -le $((percent + 4)) ] ||
        { echo "FAIL: the slider's handle is $at% along $what, expected about $percent%"; exit 1; }
}

# The slice must be the given one, give or take one: where along the track a
# slice lies depends on the theme's handle width.
expect_slice_near() {
    local what=$1 want=$2 got
    sleep 0.3
    got=$(slice_number)
    [ "$got" -ge $((want - 1)) ] && [ "$got" -le $((want + 1)) ] ||
        { echo "FAIL: $what shows slice $got, expected about $want"; exit 1; }
}

# Prints how many black, mid-grey, white and other pixels a screenshot of the
# window has, then the width and height of the area the grey pixels span, then
# how many of the other pixels lie in the slice, above the slider and the
# status line.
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
        # Under the slice, the slider's handle has white pixels of its own.
        if in_slice is None and rgb in counts:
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

# The slice must cover everything except the slider and status line under it.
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

# A trackpad swipe arrives as many small distances. Twelve quarter notches
# are three slices, not twelve.
scroll_smooth -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 stop
expect_title 'phantom.raw - slice 27 of 40'
scroll_smooth 0.5 0.5 0.5 0.5 stop
expect_title 'phantom.raw - slice 25 of 40'

# Two swipes of less than a notch each do not add up to one: were the first
# kept, the whole notch after them would reach slice 27.
scroll_smooth -0.6 stop
scroll_smooth -0.6 stop
scroll_smooth -1
expect_title 'phantom.raw - slice 26 of 40'

# A wheel may send one notch in tenths, or several notches at once.
scroll_smooth 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1
expect_title 'phantom.raw - slice 25 of 40'
scroll_smooth 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1
scroll_smooth 0.1
expect_title 'phantom.raw - slice 24 of 40'
scroll_smooth -3
expect_title 'phantom.raw - slice 27 of 40'
scroll_smooth 3
expect_title 'phantom.raw - slice 24 of 40'

# The slider under the slice shows where in the stack the slice is, however
# the slice was reached.
read -r slider_y slider_left slider_right handle < <(slider_state)
echo "slider: track from $slider_left to $slider_right at height $slider_y, handle at $handle on slice 24"
expect_handle "the slider on slice 24" 59
xdotool key End
expect_handle "the slider on the last slice" 98
xdotool key Home
expect_handle "the slider on the first slice" 2

# A click along the slider goes straight to the slice there.
slider_x() {
    echo $((slider_left + (slider_right - slider_left) * $1 / 100))
}
xdotool mousemove --window "$window" "$(slider_x 80)" "$slider_y" click 1
expect_slice_near "a click four fifths along the slider" 32
xdotool mousemove --window "$window" "$(slider_x 50)" "$slider_y" click 1
expect_slice_near "a click halfway along the slider" 21

# Dragging the handle follows the pointer while the button is still down, and
# dragging past either end stops at the last and first slice.
xdotool mousedown 1
xdotool mousemove --window "$window" "$(slider_x 60)" "$slider_y"
xdotool mousemove --window "$window" "$(slider_x 75)" "$slider_y"
expect_slice_near "the handle dragged three quarters along" 30
xdotool mousemove --window "$window" "$((slider_right + 60))" "$slider_y"
expect_title 'phantom.raw - slice 40 of 40'
xdotool mouseup 1
expect_handle "the slider after a drag to its right end" 98
xdotool mousemove --window "$window" "$(slider_x 98)" "$slider_y"
xdotool mousedown 1
xdotool mousemove --window "$window" "$(slider_x 40)" "$slider_y"
xdotool mousemove --window "$window" 0 "$slider_y"
expect_title 'phantom.raw - slice 1 of 40'
xdotool mouseup 1

# A slow drag along the whole track stops on every slice in turn.
xdotool mousemove --window "$window" "$(slider_x 2)" "$slider_y"
xdotool mousedown 1
visited=
for x in $(seq "$slider_left" 4 "$slider_right"); do
    xdotool mousemove --window "$window" "$x" "$slider_y"
    sleep 0.02
    visited="$visited $(slice_number)"
done
xdotool mouseup 1
sleep 0.3
visited=$(echo $visited "$(slice_number)" | tr ' ' '\n' | uniq | tr '\n' ' ')
[ "$visited" = "$(seq -s ' ' 1 40) " ] ||
    { echo "FAIL: a slow drag along the slider showed slices $visited"; exit 1; }

# With the pointer on a slider that has just been used, the keys and the
# wheel still do what they do over the image: Right is brightness and moves
# no slice, and the wheel steps one slice a notch, forward when rolled up.
xdotool mousemove --window "$window" "$(slider_x 50)" "$slider_y"
xdotool key Home
expect_title 'phantom.raw - slice 1 of 40'
xdotool key Right Up
expect_title 'phantom.raw - slice 2 of 40'
xdotool click 4
expect_title 'phantom.raw - slice 3 of 40'
xdotool click 5
expect_title 'phantom.raw - slice 2 of 40'
xdotool key r
xdotool mousemove --window "$window" 100 100

# A held Up or Down keeps stepping until the key comes up. The viewer has to
# do that itself: this display, like some desktops, repeats no held keys.
xset r off
xdotool key Home
expect_title 'phantom.raw - slice 1 of 40'
hold_key Up 1
up=$(slice_number)
echo "Up held for a second: slice 1 to $up"
[ "$up" -ge 6 ] || { echo "FAIL: holding Up only reached slice $up"; exit 1; }
expect_stopped "after Up was released"

xdotool key End
expect_title 'phantom.raw - slice 40 of 40'
hold_key Down 1
down=$(slice_number)
echo "Down held for a second: slice 40 to $down"
[ "$down" -le 35 ] || { echo "FAIL: holding Down only reached slice $down"; exit 1; }
expect_stopped "after Down was released"

# A tap is still exactly one slice.
xdotool key Up
expect_title "phantom.raw - slice $((down + 1)) of 40"

# The key's release is lost when the window loses the keyboard meanwhile,
# which without a window manager is when the pointer leaves it.
xdotool key Home
expect_title 'phantom.raw - slice 1 of 40'
xdotool keydown Up
sleep 0.6
xdotool mousemove 1000 740
sleep 0.2
expect_stopped "after the window lost the keyboard"
xdotool keyup Up
xdotool mousemove --window "$window" 100 100

# Where the display does repeat held keys, its repeats must not add to the
# viewer's own: at 200 repeats a second they would run through the volume.
xset r rate 100 200
xdotool key Home
expect_title 'phantom.raw - slice 1 of 40'
hold_key Up 0.25
fast=$(slice_number)
echo "Up held for a quarter second with fast key repeat: slice 1 to $fast"
[ "$fast" -le 10 ] || { echo "FAIL: the display's key repeats were stepped as well"; exit 1; }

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
