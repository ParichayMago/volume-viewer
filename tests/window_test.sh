#!/bin/bash
# Starts the viewer with no arguments on a private Xvfb display and checks
# that the window it opens already shows both shapes, then drives brightness,
# contrast, resizing, slice stepping, trackpad scrolling, the slice slider and
# held slice, brightness and contrast keys.
set -euo pipefail

viewer=$(realpath "${1:-build/volume-viewer}")
scroll_inject=$(realpath "${2:-build/scroll_inject.so}")
screenshot=$(realpath "${3:-build/screenshot}")
cd "$(dirname "$0")/.."

for tool in Xvfb xdotool xset python3; do
    command -v "$tool" >/dev/null || { echo "FAIL: the window test needs $tool, which is not installed"; exit 1; }
done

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
    "$screenshot" "$window" "$work/shot.png"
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

# The image area's left column is black margin; under it the column has the
# window's own background colour.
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

# Finds the slice in a screenshot of the window, as the rectangle inside the
# dim grey outline around it, or up to the edge of the image area where the
# slice has no margin, in an image area of the given height. The slice
# has to be at neutral brightness and contrast. Prints how many black,
# mid-grey, white and other pixels that rectangle has, then the width and
# height of the area the grey pixels span, then the rectangle's left, top,
# width and height, then how many of its pixels differ from the first pixel of
# their voxel, taking each of the slice's 40 x 40 voxels for a block of the
# same whole number of pixels. Of the area outside the rectangle, it prints
# how many of the pixels right against the rectangle are not the outline's
# grey, then how many of those further out are not black.
count_greys() {
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$1" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
width, height = pixbuf.get_width(), pixbuf.get_height()
area_height = int(sys.argv[2])
grey = (130, 130, 130)
counts = {(0, 0, 0): 0, grey: 0, (255, 255, 255): 0}
outline = (80, 80, 80)

def pixel(x, y):
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

# The slice is centred in the image area, so it runs from the area's middle
# out to the outline, both along the area's middle column and along the row
# through the middle of the slice. Where it has no margin there is no outline
# and it runs to the area's edge. None of the slice's greys is the outline's.
def between_outline(line):
    first = last = len(line) // 2
    while first > 0 and line[first - 1] != outline:
        first -= 1
    while last < len(line) - 1 and line[last + 1] != outline:
        last += 1
    return first, last

top, bottom = between_outline([pixel(width // 2, y) for y in range(area_height)])
left, right = between_outline([pixel(x, (top + bottom) // 2) for x in range(width)])

voxel = max((right - left + 1) // 40, 1)
other = uneven = 0
grey_xs, grey_ys = set(), set()
for y in range(top, bottom + 1):
    for x in range(left, right + 1):
        rgb = pixel(x, y)
        if rgb != pixel(left + (x - left) // voxel * voxel, top + (y - top) // voxel * voxel):
            uneven += 1
        if rgb in counts:
            counts[rgb] += 1
            if rgb == grey:
                grey_xs.add(x)
                grey_ys.add(y)
        else:
            other += 1
unlined = margin = 0
for y in range(area_height):
    for x in range(width):
        if left <= x <= right and top <= y <= bottom:
            continue
        if left - 1 <= x <= right + 1 and top - 1 <= y <= bottom + 1:
            unlined += pixel(x, y) != outline
        else:
            margin += pixel(x, y) != (0, 0, 0)
print(*counts.values(), other, len(grey_xs), len(grey_ys), left, top, right - left + 1, bottom - top + 1,
      uneven, unlined, margin)
EOF
}

# Scaling must not smooth: every pixel of the slice is exactly one of the
# three voxel greys, with no blended shades along the voxel edges.
expect_hard_edges() {
    [ "$1" -eq 0 ] || { echo "FAIL: $1 pixels of the slice are blended shades, voxel edges are smoothed"; exit 1; }
}

# Prints the grey shown for the background, the box and the sphere, sampled
# inside each at the opening window size (16 pixels per voxel, with 8 pixels
# of margin before the slice).
sample_shapes() {
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
greys = []
for x, y in ((48, 48), (464, 320), (224, 288)):
    r, g, b = data[y * stride + x * channels : y * stride + x * channels + 3]
    assert r == g == b, f"pixel at {x},{y} is not grey: {r},{g},{b}"
    greys.append(r)
print(*greys)
EOF
}

# Prints the brightness setting, from -10 to 0, that the sphere on slice 21
# shows at neutral contrast: each step down dims white by a twentieth of the
# grey range. Settings above neutral leave white alone and read as 0.
brightness_step() {
    local background box sphere
    read -r background box sphere < <(sample_shapes)
    python3 -c "print(round(($sphere - 255) / 12.75))"
}

# Background, box and sphere must each differ by at least 32 grey levels.
expect_distinct() {
    local what=$1 background=$2 box=$3 sphere=$4
    echo "$what: background $background, box $box, sphere $sphere"
    [ $((box - background)) -ge 32 ] && [ $((sphere - box)) -ge 32 ] ||
        { echo "FAIL: shapes are not clearly distinct at $what"; exit 1; }
}

# Takes a fresh look at the slice in a window of the given size. Every voxel
# must be a square of the given number of pixels, which makes the slice 40
# times that each way, the whole of it inside the image area and in the middle
# of it, give or take a pixel of rounding. Right around it, wherever it has a
# margin, there must be a dim grey outline one pixel wide, and nothing but
# black beyond that.
expect_fitted() {
    local width=$1 height=$2 zoom=$3 side=$(($3 * 40)) area_h=$(($2 - strip)) uneven unlined margin
    read -r black grey white blended box_w box_h slice_x slice_y slice_w slice_h uneven unlined margin \
        < <(count_greys "$area_h")
    echo "${width}x${height}: slice ${slice_w}x${slice_h} at $slice_x,$slice_y, box spans ${box_w}x${box_h} pixels, $blended blended, $uneven outside their voxel's block, $unlined missing from its outline, $margin not black beyond that"
    [ "$unlined" -eq 0 ] ||
        { echo "FAIL: $unlined pixels right around the slice are not its dim grey outline"; exit 1; }
    [ "$margin" -eq 0 ] ||
        { echo "FAIL: $margin pixels of the margins around the slice's outline are not black"; exit 1; }
    [ "$slice_w" -eq "$side" ] && [ "$slice_h" -eq "$side" ] ||
        { echo "FAIL: the slice should be ${side}x${side} pixels in a ${width}x${height} window, got ${slice_w}x${slice_h}"; exit 1; }
    [ $((2 * slice_x + side - width)) -ge -1 ] && [ $((2 * slice_x + side - width)) -le 1 ] &&
        [ $((2 * slice_y + side - area_h)) -ge -1 ] && [ $((2 * slice_y + side - area_h)) -le 1 ] ||
        { echo "FAIL: the slice is not centred in a ${width}x${height} window, it is at $slice_x,$slice_y"; exit 1; }
    expect_hard_edges "$blended"
    [ "$uneven" -eq 0 ] ||
        { echo "FAIL: voxels are not all ${zoom}x${zoom} pixels, $uneven pixels lie outside their voxel's block"; exit 1; }
    # The box section is 7 x 13 voxels and the sphere section 197.
    [ "$box_w" -eq $((7 * zoom)) ] && [ "$box_h" -eq $((13 * zoom)) ] ||
        { echo "FAIL: the box should span $((7 * zoom))x$((13 * zoom)) pixels, got ${box_w}x${box_h}"; exit 1; }
    [ "$grey" -eq $((7 * 13 * zoom * zoom)) ] && [ "$white" -eq $((197 * zoom * zoom)) ] ||
        { echo "FAIL: the box and the sphere are not fully visible in a ${width}x${height} window"; exit 1; }
}

resize() {
    xdotool windowsize --sync "$window" "$1" "$2"
}

expect_title 'phantom.raw - slice 21 of 40'
eval "$(xdotool getwindowgeometry --shell "$window" | grep -E '^(WIDTH|HEIGHT)=')"
open_w=$WIDTH
open_h=$HEIGHT
# The window opens with the slice at 16 pixels a voxel and 8 pixels of margin
# on every side of it, so the outline is all there from the start. The slider
# and the status line under the image area keep their height at every size.
strip=$((open_h - 656))
[ "$open_w" -eq 656 ] && [ "$strip" -gt 0 ] ||
    { echo "FAIL: the window should open 656 pixels wide and taller than that, it is ${open_w}x${open_h}"; exit 1; }
expect_fitted "$open_w" "$open_h" 16
[ "$slice_x $slice_y" = "8 8" ] ||
    { echo "FAIL: the slice should open with 8 pixels of margin, it is at $slice_x,$slice_y"; exit 1; }

# Without a window manager, keys go to the window under the pointer.
xdotool mousemove --window "$window" 100 100

# Brightness on Left/Right and contrast on [ and ], each held well
# past its limit, in all four combinations of extremes.
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: neutral greys are $background $box $sphere, expected 0 130 255"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 Right
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest" "$background" "$box" "$sphere"
[ "$box" -gt 170 ] || { echo "FAIL: Right did not brighten the slice"; exit 1; }
[ "$background" -eq 0 ] && [ "$sphere" -eq 255 ] ||
    { echo "FAIL: Right moved black or white, it should lift only the greys between them"; exit 1; }
brightest_gap=$((sphere - box))

xdotool key --repeat 30 --repeat-delay 10 bracketright
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest, most contrast" "$background" "$box" "$sphere"
[ "$box" -gt 200 ] || { echo "FAIL: ] did not raise the contrast"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 bracketleft
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest, least contrast" "$background" "$box" "$sphere"
[ $((sphere - box)) -lt "$brightest_gap" ] || { echo "FAIL: [ did not lower the contrast"; exit 1; }
[ "$background" -eq 0 ] || { echo "FAIL: [ lifted the black background to $background"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 Left
read -r background box sphere < <(sample_shapes)
expect_distinct "darkest, least contrast" "$background" "$box" "$sphere"
[ "$sphere" -lt 150 ] || { echo "FAIL: Left did not darken the slice"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 bracketright
read -r background box sphere < <(sample_shapes)
expect_distinct "darkest, most contrast" "$background" "$box" "$sphere"

# None of that may have moved the slice.
expect_title 'phantom.raw - slice 21 of 40'
xdotool key r
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: R did not reset the greys, got $background $box $sphere"; exit 1; }

# The whole slice stays inside a window of any shape, centred, at the most
# whole pixels a voxel that fit; the opening margin is not kept. In a wide
# window the image area's height decides that. The second width leaves an odd
# number of pixels to share between the sides.
wide_zoom=$(((500 - strip) / 40))
resize 900 500
expect_fitted 900 500 "$wide_zoom"
resize 901 500
expect_fitted 901 500 "$wide_zoom"

# In a tall window the width decides: 10 pixels a voxel fill 400 exactly, with
# margins and outline above and below only, and are still the most that fit
# in 415. Nothing is cropped at the sides.
resize 400 700
expect_fitted 400 700 10
[ "$slice_x" -eq 0 ] || { echo "FAIL: the slice should span a 400 pixel window, it starts at $slice_x"; exit 1; }
resize 415 701
expect_fitted 415 701 10

resize "$open_w" "$open_h"

xdotool key Up Up Up Up
expect_title 'phantom.raw - slice 25 of 40'
read -r black grey white blended box_w box_h slice_x slice_y slice_w slice_h _ < <(count_greys $((open_h - strip)))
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

# A held Left or Right keeps stepping the brightness the same way, and a held
# [ or ] the contrast, but at 8 steps a second: there are only 10 either side
# of neutral, and a hold has to be easy to end on a chosen one. Slice 21 has
# all three greys to read the setting from.
xdotool key Home
xdotool key --repeat 20 --repeat-delay 10 Up
expect_title 'phantom.raw - slice 21 of 40'
xdotool key r
hold_key Left 2.5
dark=$(brightness_step)
echo "Left held for two and a half seconds: brightness 0 to $dark"
[ "$dark" -eq -10 ] || { echo "FAIL: holding Left only reached brightness $dark"; exit 1; }

hold_key Right 1
bright=$(brightness_step)
echo "Right held for a second: brightness -10 to $bright"
[ "$bright" -ge -7 ] || { echo "FAIL: holding Right only reached brightness $bright"; exit 1; }
[ "$bright" -le -1 ] || { echo "FAIL: holding Right ran as far as neutral brightness, too fast to stop on a step"; exit 1; }
[ "$(brightness_step)" -eq "$bright" ] ||
    { echo "FAIL: brightness went on after Right was released, from $bright to $(brightness_step)"; exit 1; }

# A tap is still exactly one step.
xdotool key Right
[ "$(brightness_step)" -eq $((bright + 1)) ] ||
    { echo "FAIL: a tap on Right took brightness $bright to $(brightness_step)"; exit 1; }

# Each step down in contrast dims white by a fiftieth of the grey range, 5.1
# grey levels, and the box by less. Holding [ leaves the brightness alone:
# lower brightness would dim the box and the sphere alike.
xdotool key r
hold_key bracketleft 1
read -r background box sphere < <(sample_shapes)
echo "[ held for a second: background $background, box $box, sphere $sphere"
[ "$sphere" -le 240 ] || { echo "FAIL: holding [ lowered the contrast by under three steps"; exit 1; }
[ "$sphere" -ge 209 ] || { echo "FAIL: holding [ ran to the lowest contrast, too fast to stop on a step"; exit 1; }
[ "$background" -eq 0 ] && [ "$box" -ge $((sphere * 130 / 255 + 3)) ] ||
    { echo "FAIL: holding [ changed the brightness"; exit 1; }
[ "$(sample_shapes)" = "$background $box $sphere" ] ||
    { echo "FAIL: contrast went on after [ was released"; exit 1; }
expect_title 'phantom.raw - slice 21 of 40'
xdotool key r

# Left and Right are brightness with Shift down as well; contrast has its
# own keys.
xdotool key shift+Left
[ "$(brightness_step)" -eq -1 ] || { echo "FAIL: Shift+Left did not lower the brightness one step"; exit 1; }
xdotool key r

# { and } are the bracket keys with Shift down, and change the contrast as
# those do: three steps down dim the sphere by 15 grey levels.
xdotool key braceleft braceleft braceleft
read -r background box sphere < <(sample_shapes)
[ "$background $sphere" = "0 240" ] ||
    { echo "FAIL: { three times did not lower the contrast three steps, the sphere is $sphere"; exit 1; }
xdotool key braceright braceright braceright
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: } three times did not bring the contrast back, got $background $box $sphere"; exit 1; }

# Where the display does repeat held keys, its repeats must not add to the
# viewer's own: at 200 repeats a second they would run through the volume,
# and through the brightness.
xset r rate 100 200
hold_key Left 0.25
fast=$(brightness_step)
echo "Left held for a quarter second with fast key repeat: brightness 0 to $fast"
[ "$fast" -le -1 ] && [ "$fast" -ge -3 ] ||
    { echo "FAIL: the display's key repeats were stepped as well"; exit 1; }
xdotool key r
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
