#!/bin/bash
# Starts the viewer with no arguments on a private Xvfb display and checks
# that the window it opens already shows both shapes in an axial and a coronal
# slice and in the 3D view side by side, then drives brightness, contrast,
# drags that turn the volume in the 3D view and the key that turns it back,
# resizing, slice stepping, trackpad
# scrolling, the slice sliders, clicks and drags in either slice that move the
# other view and its crosshair, and held slice, brightness and contrast keys.
# Last it opens other volumes with Ctrl+O and the file picker, and by
# dropping their files on the window.
set -euo pipefail

viewer=$(realpath "${1:-build/volume-viewer}")
scroll_inject=$(realpath "${2:-build/scroll_inject.so}")
screenshot=$(realpath "${3:-build/screenshot}")
drag_source=$(realpath "${4:-build/drag_source}")
cd "$(dirname "$0")/.."

for tool in Xvfb xdotool python3; do
    command -v "$tool" >/dev/null || { echo "FAIL: the window test needs $tool, which is not installed"; exit 1; }
done
# xset sets how the display repeats held keys. Without it the check that
# needs the display to repeat them fast is left out, and the rest is run
# with the display repeating held keys the way it does.
skipped=
command -v xset >/dev/null || skipped="the check of held keys with the display's key repeat turned up"

work=$(mktemp -d)
xvfb_pid=
viewer_pid=
cleanup() {
    [ -n "$viewer_pid" ] && kill "$viewer_pid" 2>/dev/null
    [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT

unset WAYLAND_DISPLAY

# Some desktops turn off the GTK setting that makes a click beside a slider's
# handle go to that place. The viewer runs with it off, the harder case: its
# slice sliders have to go there all the same.
mkdir -p "$work/config/gtk-3.0"
printf '[Settings]\ngtk-primary-button-warps-slider = false\n' >"$work/config/gtk-3.0/settings.ini"

# The file picker adds the files it opens to the desktop's list of recent
# files and keeps its settings with the desktop's, and the viewer notes the
# folder a volume was last picked from in the user's state folder. The viewer
# has a list, settings and a state folder of its own here, and the user's
# stay as they are.
mkdir -p "$work/data" "$work/state"

# Starts the viewer on a screen of the given size and waits for its window.
# It opens the volume given, or the phantom that it opens with none.
start_viewer() {
    local name=phantom.raw
    [ $# -lt 2 ] || name=$(basename "$2")
    rm -f "$work/display"
    Xvfb -displayfd 3 -screen 0 "$1x24" -nolisten tcp 3>"$work/display" 2>/dev/null &
    xvfb_pid=$!
    for _ in $(seq 50); do
        [ -s "$work/display" ] && break
        sleep 0.1
    done
    export DISPLAY=":$(cat "$work/display")"

    XDG_CONFIG_HOME=$work/config XDG_DATA_HOME=$work/data XDG_STATE_HOME=$work/state GSETTINGS_BACKEND=memory \
        GTK_MODULES=$scroll_inject SCROLL_INJECT_FILE=$work/scroll "$viewer" "${@:2}" &
    viewer_pid=$!

    window=$(timeout 15 xdotool search --sync --onlyvisible --name "$name" | head -n 1)
    [ -n "$window" ] || { echo "FAIL: no viewer window appeared"; exit 1; }
}

stop_viewer() {
    kill "$viewer_pid" "$xvfb_pid"
    wait "$viewer_pid" "$xvfb_pid" 2>/dev/null || true
    viewer_pid=
    xvfb_pid=
}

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

# The window title must name the given axial and coronal slices of the
# phantom, in the order the views are in from left to right.
expect_slices() {
    expect_title "phantom.raw - coronal $2 of 40, axial $1 of 40"
}

# Prints the number of the slice the window title names for the axial view,
# or for the view given.
slice_number() {
    xdotool getwindowname "$window" | sed -E "s/.* ${1:-axial} ([0-9]+) of .*/\\1/"
}

# Each view has a third of the window's width: the coronal view on the left,
# the axial view in the middle and the 3D view, here `solid`, on the right.
# Pixels left over go to the views from the left, one each. Each slice view
# has a border 3 pixels wide around its image area, slider and caption, and
# the 3D view as much room around its image area and caption. Sets pane_x and
# pane_w to where the given view's image area starts and how wide it is in a
# window of the given width. The image areas start one border down from the
# window's top.
border=3
pane_of() {
    local place=0 third=$(($2 / 3)) spare=$(($2 % 3))
    [ "$1" = axial ] && place=1
    [ "$1" = solid ] && place=2
    pane_x=$((place * third + (place < spare ? place : spare) + border))
    pane_w=$((third + (place < spare ? 1 : 0) - 2 * border))
}

window_width() {
    xdotool getwindowgeometry --shell "$window" | sed -n 's/^WIDTH=//p'
}

# Moves the pointer over the given view's half of the window, to the given
# place counted from the corner of its image area.
point_at() {
    pane_of "$1" "$(window_width)"
    xdotool mousemove --window "$window" $((pane_x + $2)) $((border + $3))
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

# Scrolls the given view's image by the given distances, in notches and
# negative for up, as a wheel or trackpad that reports fractions of a notch
# would; `stop` is the fingers leaving a trackpad. See scroll_inject.c.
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

# Finds the axial view's slice slider, or that of the view given, in a
# screenshot of the window, in the strip between the slice and the captions.
# Prints the height its track is at, the track's left and right ends, and
# where along it the handle is.
slider_state() {
    pane_of "${1:-axial}" "$(window_width)"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "$pane_w" "$border" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
height = pixbuf.get_height()
pane_x, width, border = (int(arg) for arg in sys.argv[2:5])

# Columns count from the left edge of the view's image area.
def pixel(x, y):
    x += pane_x
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

# The image area's left column is black margin; under it the column has the
# window's own background colour.
top = next(y for y in range(border, height)
           if pixel(0, y) not in ((0, 0, 0), (130, 130, 130), (255, 255, 255)))
background = pixel(0, top)

def drawn(x, y):
    return sum(abs(a - b) for a, b in zip(pixel(x, y), background)) > 12

# The track is the first thing under the slice drawn across most of its
# width; further down that is the border of the view the keys step.
track = [y for y in range(top, min(top + 60, height)) if sum(drawn(x, y) for x in range(width)) > width * 0.8]
if not track:
    sys.exit("no slider track under the slice")
track = [y for y in track if y - track[0] == track.index(y)]
middle = (track[0] + track[-1]) // 2
xs = [x for x in range(width) if drawn(x, middle)]
# The handle is where the slider is drawn tallest.
rows = range(top, min(2 * middle - top + 1, height))
tall = [sum(drawn(x, y) for y in rows) for x in range(width)]
handle = [x for x in range(width) if tall[x] >= max(tall) * 0.8]
print(middle, pane_x + xs[0], pane_x + xs[-1], pane_x + (handle[0] + handle[-1]) // 2)
EOF
}

# The handle of the axial slider, or of the given view's, must be at the given
# percentage of the way along the track, give or take 4.
expect_handle() {
    local what=$1 percent=$2 y left right handle at
    read -r y left right handle < <(slider_state "${3:-axial}")
    at=$(((handle - left) * 100 / (right - left)))
    [ "$at" -ge $((percent - 4)) ] && [ "$at" -le $((percent + 4)) ] ||
        { echo "FAIL: the slider's handle is $at% along $what, expected about $percent%"; exit 1; }
}

# The axial slice, or the given view's, must be the given one, give or take
# one: where along the track a slice lies depends on the theme's handle width.
expect_slice_near() {
    local what=$1 want=$2 got
    sleep 0.3
    got=$(slice_number "${3:-axial}")
    [ "$got" -ge $((want - 1)) ] && [ "$got" -le $((want + 1)) ] ||
        { echo "FAIL: $what shows slice $got, expected about $want"; exit 1; }
}

# Finds the given view's slice in a screenshot of the window, as the rectangle
# inside the dim grey outline around it, or up to the edge of the view's image
# area where the slice has no margin, in image areas of the given height. The
# slice has to be at neutral brightness and contrast. Prints how many black,
# mid-grey, white and other pixels that rectangle has, then the width and
# height of the area the grey pixels span, then the rectangle's left, top,
# width and height, the left counted from the image area's, then how many of
# its pixels differ from the first pixel of their voxel, taking each of the
# slice's 40 x 40 voxels for a block of the same whole number of pixels. Of
# the area outside the rectangle, it prints how many of the pixels right
# against the rectangle are not the outline's grey, then how many of those
# further out are not black. The marks of the other view's slice are left out
# of both: they belong in the margin at either end of the row of voxels that
# slice cuts through, up to 6 pixels long, and the next two numbers are how
# many pixels there are marks and how many are not. Then comes how far the
# white pixels start below the rectangle's top. Last, for the crosshair, come
# how many pixels of the rectangle have the marks' colour, and the left, top,
# width and height of the area they span, counted from the rectangle's corner.
count_greys() {
    local view=$1 mark_row
    # The coronal view's slices are the axial slice's rows from the top; the
    # axial view's are the coronal slice's rows from the bottom.
    if [ "$view" = axial ]; then
        mark_row=$(($(slice_number coronal) - 1))
    else
        mark_row=$((40 - $(slice_number axial)))
    fi
    pane_of "$view" "$(window_width)"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "$pane_w" "$2" "$mark_row" "$border" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
pane_x, width, area_height, mark_row, pane_y = (int(arg) for arg in sys.argv[2:7])
grey = (130, 130, 130)
white = (255, 255, 255)
counts = {(0, 0, 0): 0, grey: 0, white: 0}
outline = (80, 80, 80)
mark = (255, 191, 0)

# Columns and rows count from the corner of the view's image area.
def pixel(x, y):
    x += pane_x
    y += pane_y
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

# The slice is centred in the image area, so it runs from the area's middle
# out to the outline, both along the area's middle column and along a row of
# the slice. Where it has no margin there is no outline and it runs to the
# area's edge. None of the slice's greys is the outline's.
def between_outline(line):
    first = last = len(line) // 2
    while first > 0 and line[first - 1] != outline:
        first -= 1
    while last < len(line) - 1 and line[last + 1] != outline:
        last += 1
    return first, last

top, bottom = between_outline([pixel(width // 2, y) for y in range(area_height)])
# The marks stand in the outline's place at the ends of one row of voxels.
left, right = between_outline([pixel(x, bottom if mark_row == 0 else top) for x in range(width)])

voxel = max((right - left + 1) // 40, 1)
voxel_height = max((bottom - top + 1) // 40, 1)
other = uneven = 0
grey_xs, grey_ys, white_ys, cross_xs, cross_ys = set(), set(), set(), set(), set()
for y in range(top, bottom + 1):
    for x in range(left, right + 1):
        rgb = pixel(x, y)
        if rgb != pixel(left + (x - left) // voxel * voxel, top + (y - top) // voxel_height * voxel_height):
            uneven += 1
        if rgb in counts:
            counts[rgb] += 1
            if rgb == grey:
                grey_xs.add(x)
                grey_ys.add(y)
            elif rgb == white:
                white_ys.add(y)
        else:
            other += 1
            if rgb == mark:
                cross_xs.add(x)
                cross_ys.add(y)
mark_top = top + mark_row * voxel_height
unlined = margin = marked = unmarked = 0
for y in range(area_height):
    for x in range(width):
        if left <= x <= right and top <= y <= bottom:
            continue
        if mark_top <= y < mark_top + voxel_height and (left - 6 <= x < left or right < x <= right + 6):
            marked += pixel(x, y) == mark
            unmarked += pixel(x, y) != mark
        elif left - 1 <= x <= right + 1 and top - 1 <= y <= bottom + 1:
            unlined += pixel(x, y) != outline
        else:
            margin += pixel(x, y) != (0, 0, 0)
cross = sum(pixel(x, y) == mark for y in cross_ys for x in cross_xs)
print(*counts.values(), other, len(grey_xs), len(grey_ys), left, top, right - left + 1, bottom - top + 1,
      uneven, unlined, margin, marked, unmarked, min(white_ys, default=top) - top,
      cross, min(cross_xs, default=left) - left, min(cross_ys, default=top) - top,
      max(cross_xs, default=-1) - min(cross_xs, default=0) + 1 if cross else 0,
      max(cross_ys, default=-1) - min(cross_ys, default=0) + 1 if cross else 0)
EOF
}

# Scaling must not smooth: every pixel of the slice is exactly one of the
# three voxel greys, with no blended shades along the voxel edges.
expect_hard_edges() {
    [ "$1" -eq 0 ] || { echo "FAIL: $1 pixels of the slice are blended shades, voxel edges are smoothed"; exit 1; }
}

# Prints the grey shown for the background, the box and the sphere in the
# axial slice, or in the given view's, sampled inside each at the opening
# window size (16 pixels per voxel, with 8 pixels of margin before the slice).
# Both views have to be on slice 21.
sample_shapes() {
    pane_of "${1:-axial}" "$(window_width)"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "${1:-axial}" "$border" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
pane_x, pane_y = int(sys.argv[2]), int(sys.argv[4])
greys = []
# The sphere's middle is higher up in the axial slice than in the coronal one.
for x, y in ((48, 48), (464, 320), (224, 288 if sys.argv[3] == "axial" else 320)):
    x += pane_x
    y += pane_y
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

# Takes a fresh look at the given view's slice in a window of the given size,
# with both views on slice 21. Every voxel must be a square of the given
# number of pixels, which makes the slice 40 times that each way, the whole of
# it inside the view's image area and in the middle of it, give or take a
# pixel of rounding. Right around it, wherever it has a margin, there must be
# a dim grey outline one pixel wide, and nothing but black beyond that and
# the marks of the other view's slice, which are as long as the margin has
# room for.
expect_fitted() {
    local view=$1 width=$2 height=$3 zoom=$4 side=$(($4 * 40)) area_h=$(($3 - strip))
    local uneven unlined margin marked unmarked white_top right_margin marks box_rows sphere sphere_top
    pane_of "$view" "$width"
    read -r black grey white blended box_w box_h slice_x slice_y slice_w slice_h uneven unlined margin \
        marked unmarked white_top _ < <(count_greys "$view" "$area_h")
    echo "${width}x${height}, $view: slice ${slice_w}x${slice_h} at $slice_x,$slice_y, box spans ${box_w}x${box_h} pixels, $blended blended, $uneven outside their voxel's block, $unlined missing from its outline, $margin not black beyond that, $marked pixels of marks"
    [ "$unlined" -eq 0 ] ||
        { echo "FAIL: $unlined pixels right around the $view slice are not its dim grey outline"; exit 1; }
    [ "$margin" -eq 0 ] ||
        { echo "FAIL: $margin pixels of the margins around the $view slice's outline are not black"; exit 1; }
    [ "$slice_w" -eq "$side" ] && [ "$slice_h" -eq "$side" ] ||
        { echo "FAIL: the $view slice should be ${side}x${side} pixels in a ${width}x${height} window, got ${slice_w}x${slice_h}"; exit 1; }
    [ $((2 * slice_x + side - pane_w)) -ge -1 ] && [ $((2 * slice_x + side - pane_w)) -le 1 ] &&
        [ $((2 * slice_y + side - area_h)) -ge -1 ] && [ $((2 * slice_y + side - area_h)) -le 1 ] ||
        { echo "FAIL: the $view slice is not centred in its third of a ${width}x${height} window, it is at $slice_x,$slice_y"; exit 1; }
    right_margin=$((pane_w - slice_x - side))
    marks=$((((slice_x < 6 ? slice_x : 6) + (right_margin < 6 ? right_margin : 6)) * zoom))
    [ "$marked" -eq "$marks" ] && [ "$unmarked" -eq 0 ] ||
        { echo "FAIL: the $view slice should have $marks pixels of marks beside the other view's slice, it has $marked, and $unmarked are missing"; exit 1; }
    expect_hard_edges "$blended"
    [ "$uneven" -eq 0 ] ||
        { echo "FAIL: voxels are not all ${zoom}x${zoom} pixels, $uneven pixels lie outside their voxel's block"; exit 1; }
    # The axial section of the box is 7 x 13 voxels and that of the sphere
    # 197, starting 9 rows down. The coronal section of the box is 7 x 7 and
    # that of the sphere 177: it is in axial slices 14 to 28, which are 12 to
    # 26 rows down from the last slice at the top.
    if [ "$view" = axial ]; then
        box_rows=13 sphere=197 sphere_top=9
    else
        box_rows=7 sphere=177 sphere_top=12
    fi
    [ "$box_w" -eq $((7 * zoom)) ] && [ "$box_h" -eq $((box_rows * zoom)) ] ||
        { echo "FAIL: the box should span $((7 * zoom))x$((box_rows * zoom)) pixels in the $view slice, got ${box_w}x${box_h}"; exit 1; }
    [ "$grey" -eq $((7 * box_rows * zoom * zoom)) ] && [ "$white" -eq $((sphere * zoom * zoom)) ] ||
        { echo "FAIL: the box and the sphere are not fully visible in the $view slice in a ${width}x${height} window"; exit 1; }
    [ "$white_top" -eq $((sphere_top * zoom)) ] ||
        { echo "FAIL: the sphere should start $((sphere_top * zoom)) pixels down the $view slice, it starts $white_top down"; exit 1; }
}

# Both slices must be fitted that way, at the same scale.
expect_both_fitted() {
    expect_fitted axial "$@"
    expect_fitted coronal "$@"
}

resize() {
    xdotool windowsize --sync "$window" "$1" "$2"
}

# The view the keys step has a border in a colour of its own around its image,
# slider and caption, where the other view has window background.
# Prints `framed` when the border above and beside the given view's image
# area is all of one colour that is not the window's background, `plain` when
# it is all background, and `mixed` otherwise.
border_shown() {
    pane_of "$1" "$open_w"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "$pane_w" "$border" $((open_h - strip)) <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
pane_x, width, border, area_height = (int(arg) for arg in sys.argv[2:6])

def pixel(x, y):
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

# The status line's corner is nothing but background.
background = pixel(0, pixbuf.get_height() - 1)
left, right = pane_x - border, pane_x + width + border
colours = {pixel(x, y)
           for y in range(border + area_height) for x in range(left, right)
           if y < border or x < pane_x or x >= pane_x + width}
print("plain" if colours == {background} else "framed" if len(colours) == 1 else "mixed")
EOF
}
# The border must be around the given view and not around the other.
expect_border() {
    local other=coronal
    [ "$1" = coronal ] && other=axial
    [ "$(border_shown "$1") $(border_shown "$other")" = "framed plain" ] ||
        { echo "FAIL: the $1 view should have the border and the $other view none, they are $(border_shown "$1") and $(border_shown "$other") $2"; exit 1; }
}
# Each slice view has a square image area when the window opens, 8 pixels
# larger than its slice on every side, so the outlines are all there from the
# start, and its border around that. The 3D view has a third column as wide.
# Sets open_w and open_h to the window's size and strip to the height of all
# that is above and below the image areas: the borders, the sliders, the
# captions and the status line, which keep their heights at every size.
expect_opened() {
    local zoom=$1 view
    expect_slices 21 21
    eval "$(xdotool getwindowgeometry --shell "$window" | grep -E '^(WIDTH|HEIGHT)=')"
    open_w=$WIDTH
    open_h=$HEIGHT
    strip=$((open_h - zoom * 40 - 16))
    [ "$open_w" -eq $((3 * (zoom * 40 + 16 + 2 * border))) ] && [ "$strip" -gt 0 ] ||
        { echo "FAIL: the window should open $((3 * (zoom * 40 + 16 + 2 * border))) pixels wide and taller than $((zoom * 40 + 16)), it is ${open_w}x${open_h}"; exit 1; }
    for view in axial coronal; do
        expect_fitted "$view" "$open_w" "$open_h" "$zoom"
        [ "$slice_x $slice_y" = "8 8" ] ||
            { echo "FAIL: the $view slice should open with 8 pixels of margin, it is at $slice_x,$slice_y"; exit 1; }
    done
    # The pointer is in the middle of the screen, which is over the axial view.
    expect_border axial "when the window opens"
}

# A click also leaves a small crosshair in the other view on the voxel
# clicked. Prints how many pixels of the given view's slice the crosshair's
# arms have, and the left, top, width and height of the area they span.
cross_shown() {
    count_greys "$1" $((open_h - strip)) | cut -d ' ' -f 17-
}
# The given view's slice must have the crosshair around the voxel in the given
# column and row: four arms of 6 x 2 pixels, in line with the voxel's middle,
# that begin 2 pixels from the voxel's 16 and so span 32 each way.
expect_cross() {
    local want="48 $(($2 * 16 - 8)) $(($3 * 16 - 8)) 32 32" got
    got=$(cross_shown "$1")
    [ "$got" = "$want" ] ||
        { echo "FAIL: the crosshair in the $1 slice is '$got', expected '$want' around column $2, row $3: its pixels, left, top, width and height"; exit 1; }
}
expect_no_cross() {
    local got
    got=$(cross_shown "$1")
    [ "$got" = "0 0 0 0 0" ] ||
        { echo "FAIL: the $1 slice should have no crosshair, it has '$got': its pixels, left, top, width and height"; exit 1; }
}
# With the voxel in the slice's first or last column the given view's
# crosshair has three arms, and nothing of the fourth is in the margin.
expect_cross_at_edge() {
    local got
    got=$(cross_shown "$1" | cut -d ' ' -f 1)
    [ "$got" -eq 36 ] ||
        { echo "FAIL: the crosshair at the edge of the $1 slice should have 36 pixels, it has $got"; exit 1; }
}

# Looks at the 3D view's image area in a screenshot of the window, in image
# areas of the given height. The volume turns inside a ball in the middle of
# the area that is 8 pixels short of the area's sides, and the shapes are
# looked for in there: at neutral brightness and contrast the sphere's pixels
# are the bright ones, down to 140 at its rim, and the box's are the mid-grey
# ones, 130 at the most, that have mid-grey on all four sides, which the thin
# lines along the volume's edges and the blended pixels on the sphere's rim do
# not. Prints how many pixels the sphere has and where their middle is,
# counted from the area's corner, the same for the box, then the brightest
# grey in the ball, then how many pixels outside the ball are not black,
# leaving out the corner at the bottom left that has the three arms for x, y
# and z, then how many pixels of the area have a colour, and last a checksum
# of the whole area.
solid_seen() {
    pane_of solid "$(window_width)"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "$pane_w" "$1" "$border" <<'EOF'
import hashlib
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
pane_x, width, height, pane_y = (int(arg) for arg in sys.argv[2:6])
radius = min(width, height) / 2 - 8

sphere, box = [], []
brightest = stray = coloured = 0
area = hashlib.md5()
# The greys inside the ball, and black for everything else.
greys = [[0] * width for y in range(height)]
for y in range(height):
    start = (y + pane_y) * stride + pane_x * channels
    row = data[start : start + width * channels]
    area.update(bytes(row[i] for x in range(width) for i in range(x * channels, x * channels + 3)))
    for x in range(width):
        r, g, b = row[x * channels : x * channels + 3]
        if (r, g, b) == (0, 0, 0):
            continue
        coloured += not r == g == b
        if (x + 0.5 - width / 2) ** 2 + (y + 0.5 - height / 2) ** 2 > (radius + 2) ** 2:
            stray += not (x < 80 and y >= height - 80)
        else:
            greys[y][x] = r
for y in range(1, height - 1):
    for x in range(1, width - 1):
        grey = greys[y][x]
        brightest = max(brightest, grey)
        if grey >= 136:
            sphere.append((x, y))
        elif grey >= 60 and all(60 <= beside < 136 for beside in
                                (greys[y][x - 1], greys[y][x + 1], greys[y - 1][x], greys[y + 1][x])):
            box.append((x, y))

def middle(pixels):
    return [round(sum(at) / max(len(pixels), 1)) for at in zip(*pixels)] or [0, 0]

print(len(sphere), *middle(sphere), len(box), *middle(box), brightest, stray, coloured, area.hexdigest())
EOF
}

# The 3D view must show both shapes whole at neutral brightness and contrast,
# in a window of the given size, turned so that neither is in front of the
# other: the sphere, 197 voxels at its widest, and three sides of the box,
# which are more than the largest of them, 7 x 13 voxels, but for the box's
# outermost pixels. A voxel is as many pixels as fit the volume's diagonal,
# 40 voxels each way, into the ball. Nothing of the picture may be outside
# the ball, and nothing in the view has a colour. Sets sphere_x, sphere_y,
# box_x and box_y to the middles of the two shapes and solid_sum to the
# checksum of the view.
expect_solid() {
    local what=$1 width=$2 height=$3 area_h=$(($3 - strip)) sphere box brightest stray coloured
    pane_of solid "$width"
    read -r sphere sphere_x sphere_y box box_x box_y brightest stray coloured solid_sum < <(solid_seen "$area_h")
    echo "3D view $what: sphere $sphere pixels around $sphere_x,$sphere_y, box $box pixels around $box_x,$box_y, brightest grey $brightest"
    python3 - "$pane_w" "$area_h" "$sphere" "$box" <<'EOF' ||
import sys
width, height, sphere, box = (int(arg) for arg in sys.argv[1:5])
voxel = ((min(width, height) - 16) / (40 * 3 ** 0.5)) ** 2
sys.exit(not (0.9 * 197 * voxel <= sphere <= 1.2 * 197 * voxel and 0.8 * 7 * 13 * voxel <= box <= 2 * 7 * 13 * voxel))
EOF
        { echo "FAIL: the 3D view should show the sphere and three sides of the box whole $what, it has $sphere and $box pixels of them"; exit 1; }
    [ "$stray" -eq 0 ] ||
        { echo "FAIL: $stray pixels of the 3D view are outside the ball the volume turns in $what"; exit 1; }
    [ "$coloured" -eq 0 ] ||
        { echo "FAIL: $coloured pixels of the 3D view have a colour $what"; exit 1; }
}

# Prints where in the window the middle of the 3D view's image area is, moved
# by the given distances, at the opening window size.
solid_point() {
    pane_of solid "$open_w"
    echo $((pane_x + pane_w / 2 + $1)) $((border + (open_h - strip) / 2 + $2))
}

# Drags in the 3D view with the given button, from the given place counted
# from the middle of its image area by the given distances, in steps of 25
# pixels or less. The button stays down.
solid_drag() {
    local button=$1 x=$2 y=$3 dx=$4 dy=$5 steps step
    steps=$(((${dx#-} > ${dy#-} ? ${dx#-} : ${dy#-}) / 25 + 1))
    # shellcheck disable=SC2046
    xdotool mousemove --window "$window" $(solid_point "$x" "$y") mousedown "$button"
    for step in $(seq "$steps"); do
        # shellcheck disable=SC2046
        xdotool mousemove --window "$window" $(solid_point $((x + dx * step / steps)) $((y + dy * step / steps)))
        sleep 0.01
    done
}

# On a screen too small for the three views at 16 pixels a voxel the window
# opens with the slices at the most that the screen has room for, here 7, and
# not wider than the screen.
start_viewer 1024x768
expect_opened 7
expect_solid "on a small screen" "$open_w" "$open_h"
stop_viewer

# With room for it, the slices open at 16 pixels a voxel.
start_viewer 2100x1000
expect_opened 16

# The 3D view opens with the sphere on the left and the box on the right, as
# they are in the slices, and level with each other.
expect_solid "when the window opens" "$open_w" "$open_h"
opening_sum=$solid_sum
opening_sphere_x=$sphere_x opening_sphere_y=$sphere_y opening_box_x=$box_x opening_box_y=$box_y
[ $((box_x - sphere_x)) -ge 100 ] && [ $((box_y - sphere_y)) -ge -30 ] && [ $((box_y - sphere_y)) -le 30 ] ||
    { echo "FAIL: the 3D view should open with the sphere left of the box, they are around $sphere_x,$sphere_y and $box_x,$box_y"; exit 1; }

# Without a window manager, keys go to the window under the pointer. They
# step the slices of the view the pointer is over: here the axial one.
point_at axial 100 100

# Brightness on Left/Right and contrast on [ and ], each held well
# past its limit, in all four combinations of extremes.
read -r background box sphere < <(sample_shapes)
[ "$background $box $sphere" = "0 130 255" ] ||
    { echo "FAIL: neutral greys are $background $box $sphere, expected 0 130 255"; exit 1; }

xdotool key --repeat 30 --repeat-delay 10 Right
read -r background box sphere < <(sample_shapes)
expect_distinct "brightest" "$background" "$box" "$sphere"
[ "$box" -gt 170 ] || { echo "FAIL: Right did not brighten the slice"; exit 1; }
[ "$(sample_shapes coronal)" = "$background $box $sphere" ] ||
    { echo "FAIL: the coronal slice is not as bright as the axial one, its greys are $(sample_shapes coronal)"; exit 1; }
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

# The shapes in the 3D view have the slices' brightness and contrast. Where
# the sphere faces the light it is a little short of the grey it has in the
# slices, here white dimmed to mid-grey, and far brighter than the box is
# there.
read -r _ _ _ _ _ _ solid_brightest _ < <(solid_seen $((open_h - strip)))
[ "$solid_brightest" -gt $(((sphere + box) / 2)) ] && [ "$solid_brightest" -lt "$sphere" ] ||
    { echo "FAIL: at the darkest setting the sphere is $sphere and the box $box in the slices, and the sphere up to $solid_brightest in the 3D view"; exit 1; }

# None of that may have moved the slices.
expect_slices 21 21
xdotool key r
for view in axial coronal; do
    read -r background box sphere < <(sample_shapes "$view")
    [ "$background $box $sphere" = "0 130 255" ] ||
        { echo "FAIL: R did not reset the greys of the $view slice, got $background $box $sphere"; exit 1; }
done
expect_solid "after R" "$open_w" "$open_h"
[ "$solid_sum" = "$opening_sum" ] ||
    { echo "FAIL: R did not bring the 3D view back to the brightness and contrast it opened with"; exit 1; }

# A drag in the 3D view turns the volume with the pointer, while the button is
# still down and wherever the pointer goes. A drag as long as the view is
# wide, 640 pixels, is a sixth of a turn, so 1920 pixels are half a turn: two
# drags to the left that come to that, the first over both slices, show the
# volume from behind, the mirror image of the way it opened, with the sphere
# on the right of the box.
solid_drag 1 0 0 -500 0
[ "$(solid_seen $((open_h - strip)) | cut -d ' ' -f 10)" != "$opening_sum" ] ||
    { echo "FAIL: the 3D view did not turn while the drag was going on"; exit 1; }
for x in $(seq -525 -25 -1275) -1280; do
    # shellcheck disable=SC2046
    xdotool mousemove --window "$window" $(solid_point "$x" 0)
    sleep 0.01
done
xdotool mouseup 1
solid_drag 1 300 0 -640 0
xdotool mouseup 1
expect_solid "after drags of half a turn to the left" "$open_w" "$open_h"
[ $((sphere_x - box_x)) -ge 100 ] ||
    { echo "FAIL: half a turn should bring the sphere to the right of the box, they are around $sphere_x,$sphere_y and $box_x,$box_y"; exit 1; }
mirror=$((sphere_x + opening_sphere_x - box_x - opening_box_x))
[ "$mirror" -ge -2 ] && [ "$mirror" -le 2 ] &&
    [ $((sphere_y - opening_sphere_y)) -ge -2 ] && [ $((sphere_y - opening_sphere_y)) -le 2 ] &&
    [ $((box_y - opening_box_y)) -ge -2 ] && [ $((box_y - opening_box_y)) -le 2 ] ||
    { echo "FAIL: drags of three times the width of the 3D view should turn the volume half a turn, to the mirror image of $opening_sphere_x,$opening_sphere_y and $opening_box_x,$opening_box_y: the shapes are around $sphere_x,$sphere_y and $box_x,$box_y"; exit 1; }
turned_sum=$solid_sum

# The drag moved no slice and left no crosshair, though it went over both.
expect_slices 21 21
expect_no_cross axial
expect_no_cross coronal

# The pointer moving with no button down turns nothing, and neither does a
# click or a drag with another button.
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(solid_point 200 150)
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(solid_point -100 -50) click 1
solid_drag 3 -100 -50 150 100
xdotool mouseup 3
expect_solid "after a click and a drag with the right button" "$open_w" "$open_h"
[ "$solid_sum" = "$turned_sum" ] ||
    { echo "FAIL: the 3D view turned without a drag with the left button"; exit 1; }

# A drag down turns the volume about the level axis: a quarter turn, 960
# pixels in two drags, tips it over without moving either shape sideways, and
# the same drags back up stand it up again. Each second drag starts where the
# first did and straight after it, as the second click of a double click does.
for _ in 1 2; do
    solid_drag 1 0 -240 0 480
    xdotool mouseup 1
done
turned_sphere_x=$sphere_x turned_sphere_y=$sphere_y turned_box_x=$box_x
expect_solid "after drags of a quarter turn down" "$open_w" "$open_h"
[ "$solid_sum" != "$turned_sum" ] && [ $((sphere_x - turned_sphere_x)) -ge -2 ] && [ $((sphere_x - turned_sphere_x)) -le 2 ] &&
    [ $((box_x - turned_box_x)) -ge -2 ] && [ $((box_x - turned_box_x)) -le 2 ] ||
    { echo "FAIL: a drag down should tip the volume over and keep the shapes where they are across the view, they are around $sphere_x,$sphere_y and $box_x,$box_y"; exit 1; }
for _ in 1 2; do
    solid_drag 1 0 240 0 -480
    xdotool mouseup 1
done
expect_solid "after the same drags back up" "$open_w" "$open_h"
[ $((sphere_x - turned_sphere_x)) -ge -2 ] && [ $((sphere_x - turned_sphere_x)) -le 2 ] &&
    [ $((sphere_y - turned_sphere_y)) -ge -2 ] && [ $((sphere_y - turned_sphere_y)) -le 2 ] ||
    { echo "FAIL: the drags back up should bring the sphere back to $turned_sphere_x,$turned_sphere_y, it is around $sphere_x,$sphere_y"; exit 1; }

# The 3D view has no slices. With the pointer over it the keys go on stepping
# the slices of the view the pointer was over last, which keeps its border,
# and the wheel does nothing.
point_at axial 100 100
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(solid_point 0 0)
xdotool key Up
expect_slices 22 21
expect_border axial "with the pointer over the 3D view"
xdotool click 4
sleep 0.3
expect_slices 22 21
xdotool key Down
expect_slices 21 21

# A double click and a triple click leave the volume turned as it is.
expect_solid "before a double click" "$open_w" "$open_h"
turned_sum=$solid_sum
xdotool click --repeat 2 --delay 80 1
sleep 0.6
xdotool click --repeat 3 --delay 80 1
expect_solid "after a double click and a triple click" "$open_w" "$open_h"
[ "$solid_sum" = "$turned_sum" ] && [ "$solid_sum" != "$opening_sum" ] ||
    { echo "FAIL: clicks in the 3D view turned the volume, only a drag and T should"; exit 1; }
expect_slices 21 21

# T puts the volume back the way it was when the window opened, wherever the
# pointer is: here over the axial slice, which stays on its slice. R is for
# the brightness and contrast, and leaves the volume turned as it is.
solid_drag 1 0 0 150 -60
xdotool mouseup 1
expect_solid "after a short drag" "$open_w" "$open_h"
dragged_sum=$solid_sum
[ "$dragged_sum" != "$opening_sum" ] ||
    { echo "FAIL: a short drag did not turn the 3D view"; exit 1; }
point_at axial 100 100
xdotool key r
expect_solid "after R" "$open_w" "$open_h"
[ "$solid_sum" = "$dragged_sum" ] ||
    { echo "FAIL: R turned the 3D view, it should only reset the brightness and contrast"; exit 1; }
xdotool key t
expect_solid "after T" "$open_w" "$open_h"
[ "$solid_sum" = "$opening_sum" ] ||
    { echo "FAIL: T did not turn the 3D view back to the way it opened"; exit 1; }
expect_slices 21 21

# T with Shift down is the same key, with the pointer over the 3D view as
# well, and leaves the brightness as it is: the view is back to the way it
# opened only once R has reset that too.
solid_drag 1 0 0 -90 120
xdotool mouseup 1
xdotool key Right Right Right
xdotool key shift+t
read -r background box sphere < <(sample_shapes)
[ "$box" -gt 140 ] ||
    { echo "FAIL: T reset the brightness, the box is $box in the axial slice after Right three times and T"; exit 1; }
[ "$(solid_seen $((open_h - strip)) | cut -d ' ' -f 10)" != "$opening_sum" ] ||
    { echo "FAIL: the 3D view should be brighter than it opened after Right three times and T"; exit 1; }
xdotool key r
expect_solid "after Shift+T and R" "$open_w" "$open_h"
[ "$solid_sum" = "$opening_sum" ] ||
    { echo "FAIL: Shift+T did not turn the 3D view back to the way it opened"; exit 1; }

# T pressed in the middle of a drag turns the volume back, and the drag goes
# on from there: as far again as a drag from the start, it leaves the shapes
# where that did.
solid_drag 1 0 0 120 40
xdotool mouseup 1
expect_solid "after a drag of 120 across and 40 down" "$open_w" "$open_h"
dragged="$sphere_x $sphere_y $box_x $box_y"
xdotool key t
solid_drag 1 0 0 -200 -150
xdotool key t
for step in 1 2 3 4 5; do
    # shellcheck disable=SC2046
    xdotool mousemove --window "$window" $(solid_point $((-200 + 24 * step)) $((-150 + 8 * step)))
    sleep 0.01
done
xdotool mouseup 1
expect_solid "after T in the middle of a drag, then 120 across and 40 down" "$open_w" "$open_h"
read -r dragged_sphere_x dragged_sphere_y dragged_box_x dragged_box_y <<<"$dragged"
[ $((sphere_x - dragged_sphere_x)) -ge -2 ] && [ $((sphere_x - dragged_sphere_x)) -le 2 ] &&
    [ $((sphere_y - dragged_sphere_y)) -ge -2 ] && [ $((sphere_y - dragged_sphere_y)) -le 2 ] &&
    [ $((box_x - dragged_box_x)) -ge -2 ] && [ $((box_x - dragged_box_x)) -le 2 ] &&
    [ $((box_y - dragged_box_y)) -ge -2 ] && [ $((box_y - dragged_box_y)) -le 2 ] ||
    { echo "FAIL: T in the middle of a drag should turn the volume back and let the drag go on from there: the shapes should be around $dragged, they are around $sphere_x $sphere_y $box_x $box_y"; exit 1; }
xdotool key t
expect_slices 21 21
point_at axial 100 100

# Both slices stay whole inside their thirds of a window of any shape,
# centred, at the most whole pixels a voxel that fit; the opening margin is
# not kept. In a wide window the image areas' height decides that. The second
# width leaves the views image areas of different widths. The 3D view stays
# whole inside its third as well, as large as its image area lets the volume
# turn in.
wide_zoom=$(((500 - strip) / 40))
resize 1950 500
expect_both_fitted 1950 500 "$wide_zoom"
expect_solid "in a wide window" 1950 500
resize 1951 500
expect_both_fitted 1951 500 "$wide_zoom"

# In a tall window the width decides: 10 pixels a voxel fill each third of
# 1218 less its border exactly, with margins and outline above and below only
# and no room for marks, and are still the most that fit in 415. Nothing is
# cropped at the sides.
resize 1218 700
for view in axial coronal; do
    expect_fitted "$view" 1218 700 10
    [ "$slice_x" -eq 0 ] ||
        { echo "FAIL: the $view slice should span its third of a 1218 pixel window within the border, it starts at $slice_x"; exit 1; }
done
expect_solid "in a tall window" 1218 700
resize 1264 701
expect_both_fitted 1264 701 10

resize "$open_w" "$open_h"
expect_solid "back at the opening size" "$open_w" "$open_h"
[ "$solid_sum" = "$opening_sum" ] ||
    { echo "FAIL: the 3D view is not the same again at the size the window opened with"; exit 1; }

xdotool key Up Up Up Up
expect_slices 25 21
read -r black grey white blended box_w box_h slice_x slice_y slice_w slice_h _ < <(count_greys axial $((open_h - strip)))
echo "four slices up: $black black, $grey grey (box), $white white (sphere) pixels"
[ "$grey" -lt 1000 ] || { echo "FAIL: the box should have ended by slice 25"; exit 1; }
[ "$white" -gt 10000 ] || { echo "FAIL: the sphere should still be visible on slice 25"; exit 1; }

xdotool key Down
expect_slices 24 21

xdotool click 5 # one notch of scroll wheel down
expect_slices 23 21
xdotool click 4
expect_slices 24 21

# A trackpad swipe arrives as many small distances. Twelve quarter notches
# are three slices, not twelve.
scroll_smooth axial -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 -0.25 stop
expect_slices 27 21
scroll_smooth axial 0.5 0.5 0.5 0.5 stop
expect_slices 25 21

# Two swipes of less than a notch each do not add up to one: were the first
# kept, the whole notch after them would reach slice 27.
scroll_smooth axial -0.6 stop
scroll_smooth axial -0.6 stop
scroll_smooth axial -1
expect_slices 26 21

# A wheel may send one notch in tenths, or several notches at once.
scroll_smooth axial 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1
expect_slices 25 21
scroll_smooth axial 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1 0.1
scroll_smooth axial 0.1
expect_slices 24 21
scroll_smooth axial -3
expect_slices 27 21
scroll_smooth axial 3
expect_slices 24 21

# Each view counts its own notches: part of one over the coronal slice adds
# nothing to the axial view's, and the rest of it steps the coronal slice.
scroll_smooth axial -0.6
scroll_smooth coronal -0.6
expect_slices 24 21
scroll_smooth coronal -0.6 stop
expect_slices 24 22
scroll_smooth axial stop
scroll_smooth coronal 1
expect_slices 24 21

# The slider under each slice shows where in the stack the slice is, however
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
# Past the right end the pointer is over the 3D view. GTK moves a dragged
# slider one movement late once the pointer is off it, which the many small
# movements of a real pointer hide; hence the two here.
xdotool mousemove --window "$window" "$((slider_right + 30))" "$slider_y"
xdotool mousemove --window "$window" "$((slider_right + 60))" "$slider_y"
expect_slices 40 21
xdotool mouseup 1
expect_handle "the slider after a drag to its right end" 98
xdotool mousemove --window "$window" "$(slider_x 98)" "$slider_y"
xdotool mousedown 1
xdotool mousemove --window "$window" "$(slider_x 40)" "$slider_y"
# Past the left end the pointer is over the coronal view, and the same goes.
xdotool mousemove --window "$window" "$((slider_left - 30))" "$slider_y"
xdotool mousemove --window "$window" "$((slider_left - 60))" "$slider_y"
expect_slices 1 21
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
expect_slices 1 21
xdotool key Right Up
expect_slices 2 21
xdotool click 4
expect_slices 3 21
xdotool click 5
expect_slices 2 21
xdotool key r

# The coronal view's slider is under its slice and moves that view alone.
read -r coronal_y coronal_left coronal_right handle < <(slider_state coronal)
echo "coronal slider: track from $coronal_left to $coronal_right at height $coronal_y, handle at $handle on slice 21"
[ "$coronal_y" -eq "$slider_y" ] && [ "$coronal_right" -lt "$slider_left" ] ||
    { echo "FAIL: the coronal view's slider should be beside the axial view's"; exit 1; }
expect_handle "the coronal slider on slice 21" 51 coronal
xdotool mousemove --window "$window" $((coronal_left + (coronal_right - coronal_left) * 80 / 100)) "$coronal_y" click 1
expect_slice_near "a click four fifths along the coronal slider" 32 coronal
expect_handle "the coronal slider after a click four fifths along it" 80 coronal
[ "$(slice_number axial)" -eq 2 ] ||
    { echo "FAIL: the coronal view's slider moved the axial slice to $(slice_number axial)"; exit 1; }

# The keys and the wheel step the slices of the view the pointer is over, or
# was over last: over the coronal view's slider, image and caption that is
# the coronal slice, and Home and End are its first and last.
xdotool key Home
expect_slices 2 1
xdotool key Up Up
expect_slices 2 3
xdotool click 4
expect_slices 2 4
point_at coronal 100 100
xdotool key End
expect_slices 2 40
xdotool key Down Page_Down
expect_slices 2 38
xdotool click 5
expect_slices 2 37
point_at coronal 100 $((coronal_y + 20 - border))
xdotool key Page_Up
expect_slices 2 38

# The caption of the view the keys step is drawn heavier, with the keys' hint
# after it. Prints how much is drawn in the strip under the given view's
# slider, which besides its caption is its part of the status line. The rows
# drawn all the way across are the view's border and are left out.
caption_ink() {
    pane_of "$1" "$open_w"
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$pane_x" "$pane_w" $((slider_y + 12)) <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
pane_x, width, top = (int(arg) for arg in sys.argv[2:5])

def pixel(x, y):
    x += pane_x
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

background = pixel(0, top)
rows = [[pixel(x, y) != background for x in range(width)] for y in range(top, pixbuf.get_height())]
print(sum(sum(row) for row in rows if sum(row) < width))
EOF
}

# The border is now around the coronal view.
expect_border coronal "with the pointer over the coronal view's caption"
axial_plain=$(caption_ink axial)
coronal_heavy=$(caption_ink coronal)

# Over the status line the pointer is over neither view, and the keys stay
# with the coronal one.
xdotool mousemove --window "$window" 100 $((open_h - 4))
[ "$(caption_ink axial) $(caption_ink coronal)" = "$axial_plain $coronal_heavy" ] ||
    { echo "FAIL: the captions changed with the pointer over the status line"; exit 1; }
expect_border coronal "with the pointer over the status line"
xdotool key Up Down
expect_slices 2 38

point_at axial 100 100
expect_border axial "with the pointer over the axial slice"
axial_heavy=$(caption_ink axial)
coronal_plain=$(caption_ink coronal)
xdotool key Up
expect_slices 3 38
echo "captions: axial $axial_plain pixels drawn and $axial_heavy with the pointer over it, coronal $coronal_plain and $coronal_heavy"
[ "$axial_heavy" -gt "$axial_plain" ] && [ "$coronal_heavy" -gt "$coronal_plain" ] ||
    { echo "FAIL: the caption of the view under the pointer is not drawn heavier than the other"; exit 1; }

# A click in the axial slice moves the coronal view to its slice through the
# row clicked, and a click in the coronal slice moves the axial view. Neither
# moves the view clicked in. Clicks the middle of the voxel in the given
# column and row of the given view's slice, both counted from 0, at the
# opening window size.
voxel_at() {
    pane_of "$1" "$open_w"
    echo $((pane_x + 8 + $2 * 16 + 8)) $((8 + $3 * 16 + 8))
}
click_voxel() {
    # shellcheck disable=SC2046
    xdotool mousemove --window "$window" $(voxel_at "$@") click 1
}

# The given view's slice must show the given numbers of voxels of the box and
# of the sphere, less the few pixels of them that a crosshair may cover. Level
# with the row the other view's slice cuts through, it must have 6 pixels of
# marks at either end of the row's 16, and around it nothing but those, the
# outline and black.
expect_shapes() {
    local view=$1 want="$2 $3 192 0 0 0" grey white marked unmarked unlined margin got
    read -r _ grey white _ _ _ _ _ _ _ _ unlined margin marked unmarked _ \
        < <(count_greys "$view" $((open_h - strip)))
    grey=$(((grey + 255) / 256))
    white=$(((white + 255) / 256))
    got="$grey $white $marked $unmarked $unlined $margin"
    echo "$view slice $(slice_number "$view"): box $grey voxels, sphere $white voxels, $marked pixels of marks"
    [ "$got" = "$want" ] ||
        { echo "FAIL: the $view slice has '$got', expected '$want': voxels of the box and of the sphere, pixels of marks, of marks missing, of outline missing and of margin not black"; exit 1; }
}

# The box starts at row 13 of the axial slice, which is coronal slice 14. The
# axial slice is the 21st, which is row 19 of the coronal slice.
xdotool key Home
xdotool key --repeat 20 --repeat-delay 10 Up
expect_slices 21 38
expect_no_cross axial
expect_no_cross coronal
click_voxel axial 28 13
expect_slices 21 14
expect_shapes coronal 49 145
expect_shapes axial 91 197
expect_cross coronal 28 19
expect_no_cross axial

# The crosshair stays on the voxel clicked when the view clicked in moves on,
# which the marks beside the slice follow, and is there only while the other
# view shows the slice that voxel is in.
xdotool key Up Up
expect_slices 23 14
expect_cross coronal 28 19
expect_shapes coronal 49 145
xdotool key Down Down
point_at coronal 100 100
xdotool key Up
expect_slices 21 15
expect_no_cross coronal
xdotool key Down
expect_slices 21 14
expect_cross coronal 28 19
point_at axial 100 100

click_voxel axial 28 12
expect_slices 21 13
expect_shapes coronal 0 121
expect_cross coronal 28 19
# Wherever along the row, and at the first and last rows.
click_voxel axial 0 0
expect_slices 21 1
expect_cross_at_edge coronal
expect_shapes coronal 0 0
click_voxel axial 39 39
expect_slices 21 40
expect_cross_at_edge coronal
expect_shapes coronal 0 0
click_voxel axial 3 20
expect_slices 21 21
expect_cross coronal 3 19

# The coronal slice has the last axial slice in its top row and the first in
# its bottom row. The box ends at axial slice 24, 16 rows down.
click_voxel coronal 28 16
expect_slices 24 21
expect_shapes axial 91 177
expect_shapes coronal 49 177
# The crosshair is now in the axial slice, in the row that is coronal slice
# 21, and the one in the coronal slice is gone.
expect_cross axial 28 20
expect_no_cross coronal
click_voxel coronal 28 15
expect_slices 25 21
expect_shapes axial 0 145
click_voxel coronal 39 0
expect_slices 40 21
click_voxel coronal 0 39
expect_slices 1 21
click_voxel coronal 13 19
expect_slices 21 21
expect_cross axial 13 20

# The margins and the outline belong to no slice: clicks there move nothing,
# and neither does a click with another button.
point_at axial 3 100
xdotool click 1
point_at axial 100 7
xdotool click 1
point_at coronal 300 3
xdotool click 1
point_at coronal 652 300
xdotool click 1
point_at coronal 300 100
xdotool click 3
sleep 0.3
expect_slices 21 21
expect_cross axial 13 20
expect_no_cross coronal

# With the button held down the other view and its crosshair follow the
# pointer, the crosshair along a row as well, and stay on the first or last
# slice and column while the pointer is beyond the slice's edge.
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 10 10) mousedown 1
expect_slices 21 11
expect_cross coronal 10 19
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 10 20)
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 30 30)
expect_slices 21 31
expect_cross coronal 30 19
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 12 30)
expect_slices 21 31
expect_cross coronal 12 19
point_at axial 100 $((open_h - 10))
expect_slices 21 40
point_at axial 100 0
expect_slices 21 1
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at coronal 5 25)
expect_slices 21 26
expect_cross_at_edge coronal
xdotool mouseup 1
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at coronal 5 30)
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 5 30)
sleep 0.3
expect_slices 21 26

# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at coronal 20 5) mousedown 1
expect_slices 35 26
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at coronal 20 12)
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at coronal 20 22)
expect_slices 18 26
xdotool mouseup 1

# A button that goes down in the margin drags nothing.
point_at axial 3 100
xdotool mousedown 1
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 10 5)
# shellcheck disable=SC2046
xdotool mousemove --window "$window" $(voxel_at axial 10 6)
xdotool mouseup 1
sleep 0.3
expect_slices 18 26

# The other view follows the pointer the whole way: a slow drag down a slice
# takes it through every one of its slices in turn. Drags down the given
# view's slice from its top row to its bottom row and prints the slices the
# other view showed on the way.
slices_dragged_through() {
    local view=$1 other=$2 x y visited=
    read -r x y < <(voxel_at "$view" 20 0)
    xdotool mousemove --window "$window" "$x" "$y" mousedown 1
    for y in $(seq "$y" 4 $((y + 39 * 16))); do
        xdotool mousemove --window "$window" "$x" "$y"
        sleep 0.02
        visited="$visited $(slice_number "$other")"
    done
    xdotool mouseup 1
    sleep 0.3
    # shellcheck disable=SC2086
    echo $visited "$(slice_number "$other")" | tr ' ' '\n' | uniq | tr '\n' ' '
}
visited=$(slices_dragged_through axial coronal)
[ "$visited" = "$(seq -s ' ' 1 40) " ] ||
    { echo "FAIL: a slow drag down the axial slice showed coronal slices $visited"; exit 1; }
visited=$(slices_dragged_through coronal axial)
[ "$visited" = "$(seq -s ' ' 40 -1 1) " ] ||
    { echo "FAIL: a slow drag down the coronal slice showed axial slices $visited"; exit 1; }
click_voxel axial 5 25
expect_slices 1 26

# The keys follow a click from one view to the other and back: after each
# click they step the slices of the view clicked in, which has the border.
click_voxel coronal 20 19
expect_slices 21 26
expect_border coronal "after a click in the coronal slice"
xdotool key Down
expect_slices 21 25
xdotool key --repeat 4 --repeat-delay 10 Down
expect_slices 21 21
click_voxel axial 20 30
expect_slices 21 31
expect_border axial "after a click in the axial slice"
xdotool key Up Up
expect_slices 23 31
xdotool key Page_Down
expect_slices 22 31
click_voxel coronal 20 19
expect_slices 21 31
expect_border coronal "after a second click in the coronal slice"
xdotool key Home
expect_slices 21 1
xdotool click 4
expect_slices 21 2
click_voxel axial 20 20
expect_slices 21 21
expect_border axial "after a second click in the axial slice"
xdotool key End
expect_slices 40 21
xdotool key Home Up
expect_slices 2 21
point_at axial 100 100

# A held Up or Down keeps stepping until the key comes up. The viewer has to
# do that itself: this display, like some desktops, repeats no held keys.
# Where xset is not there to turn that off, the display's repeats arrive as
# well, and the viewer steps at its own pace all the same.
[ -n "$skipped" ] || xset r off
xdotool key Home
expect_slices 1 21
hold_key Up 1
up=$(slice_number)
echo "Up held for a second: slice 1 to $up"
[ "$up" -ge 6 ] || { echo "FAIL: holding Up only reached slice $up"; exit 1; }
expect_stopped "after Up was released"

xdotool key End
expect_slices 40 21
hold_key Down 1
down=$(slice_number)
echo "Down held for a second: slice 40 to $down"
[ "$down" -le 35 ] || { echo "FAIL: holding Down only reached slice $down"; exit 1; }
expect_stopped "after Down was released"

# A tap is still exactly one slice.
xdotool key Up
expect_slices $((down + 1)) 21

# A held key goes on stepping the view it went down over when the pointer
# moves over the other one, which a tap then steps.
xdotool key Home
expect_slices 1 21
xdotool keydown Up
sleep 0.2
point_at coronal 100 100
sleep 0.8
xdotool keyup Up
sleep 0.2
moved=$(slice_number)
echo "Up held for a second, the pointer moved to the coronal view meanwhile: axial slice 1 to $moved"
[ "$moved" -ge 6 ] && [ "$(slice_number coronal)" -eq 21 ] ||
    { echo "FAIL: a held Up should stay with the axial view, the slices are $moved and $(slice_number coronal)"; exit 1; }
xdotool key Up
expect_slices "$moved" 22
xdotool key End
expect_slices "$moved" 40
hold_key Down 1
down=$(slice_number coronal)
echo "Down held for a second over the coronal view: slice 40 to $down"
[ "$down" -le 35 ] && [ "$down" -gt 1 ] && [ "$(slice_number)" -eq "$moved" ] ||
    { echo "FAIL: holding Down over the coronal view left the slices at $(slice_number) and $down"; exit 1; }
click_voxel axial 3 20
expect_slices "$moved" 21

# The key's release is lost when the window loses the keyboard meanwhile,
# which without a window manager is when the pointer leaves it.
xdotool key Home
expect_slices 1 21
xdotool keydown Up
sleep 0.6
xdotool mousemove 2050 990
sleep 0.2
expect_stopped "after the window lost the keyboard"
xdotool keyup Up
point_at axial 100 100

# A held Left or Right keeps stepping the brightness the same way, and a held
# [ or ] the contrast, but at 8 steps a second: there are only 10 either side
# of neutral, and a hold has to be easy to end on a chosen one. Slice 21 has
# all three greys to read the setting from.
xdotool key Home
xdotool key --repeat 20 --repeat-delay 10 Up
expect_slices 21 21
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
expect_slices 21 21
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
if [ -z "$skipped" ]; then
    xset r rate 100 200
    hold_key Left 0.25
    fast=$(brightness_step)
    echo "Left held for a quarter second with fast key repeat: brightness 0 to $fast"
    [ "$fast" -le -1 ] && [ "$fast" -ge -3 ] ||
        { echo "FAIL: the display's key repeats were stepped as well"; exit 1; }
    xdotool key r
    xdotool key Home
    expect_slices 1 21
    hold_key Up 0.25
    fast=$(slice_number)
    echo "Up held for a quarter second with fast key repeat: slice 1 to $fast"
    [ "$fast" -le 10 ] || { echo "FAIL: the display's key repeats were stepped as well"; exit 1; }
else
    echo "SKIP: $skipped, as xset is not installed"
fi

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
kill "$xvfb_pid"
wait "$xvfb_pid" 2>/dev/null || true
xvfb_pid=

# Ctrl+O opens a file picker, and the volume chosen in it takes the place of
# the one on screen. Until a volume has been picked, the picker opens in the
# folder of the volume on screen, so the viewer starts on a copy of the
# phantom in a folder of the test's own.
# Beside the phantom the folder has two more volumes, and the picker lists
# the five files by name: first 16bit.json, a volume of a type the viewer
# cannot show, then other.json and other.raw, a volume of 30 x 20 x 24 voxels
# with a white block and a grey one, and then the phantom's two.
mkdir "$work/volumes"
cp fixtures/phantom.raw fixtures/phantom.json "$work/volumes"
python3 - "$work/volumes" <<'EOF'
import json
import sys

folder = sys.argv[1]
nx, ny, nz = 30, 20, 24
voxels = bytearray(nx * ny * nz)
for z in range(nz):
    for y in range(ny):
        for x in range(nx):
            if 2 <= x <= 9 and 3 <= y <= 11 and 4 <= z <= 15:
                voxels[x + nx * (y + ny * z)] = 255
            elif 18 <= x <= 27 and 9 <= y <= 17 and 10 <= z <= 21:
                voxels[x + nx * (y + ny * z)] = 120
with open(f"{folder}/other.raw", "wb") as raw:
    raw.write(voxels)
with open(f"{folder}/other.json", "w") as meta:
    json.dump({"file": "other.raw", "dimensions": [nx, ny, nz], "type": "uint8"}, meta)
with open(f"{folder}/16bit.json", "w") as meta:
    json.dump({"file": "16bit.raw", "dimensions": [4, 4, 4], "type": "uint16"}, meta)
EOF

# The viewer must have the given number of windows on screen: its own, and
# the file picker while that is open.
expect_windows() {
    local count
    for _ in $(seq 50); do
        count=$(xdotool search --onlyvisible --pid "$viewer_pid" 2>/dev/null | wc -l) || true
        [ "$count" -eq "$1" ] && return 0
        sleep 0.1
    done
    echo "FAIL: the viewer has $count windows on screen $2, expected $1"
    exit 1
}

# Presses Ctrl+O and waits for the file picker and for its list of files,
# which it reads once it is open: its picture has then stopped changing. The
# list has the keyboard, and Home goes to its first file and End to its last.
open_picker() {
    local picker before='' now
    xdotool key ctrl+o
    picker=$(timeout 15 xdotool search --sync --onlyvisible --name '^Open a volume$' | head -n 1) || true
    [ -n "$picker" ] || { echo "FAIL: Ctrl+O opened no file picker"; exit 1; }
    sleep 0.5
    for _ in $(seq 30); do
        "$screenshot" "$picker" "$work/picker.png"
        now=$(md5sum <"$work/picker.png")
        [ "$now" = "$before" ] && return 0
        before=$now
        sleep 0.3
    done
    echo "FAIL: the file picker did not come to rest"
    exit 1
}

# Saves a picture of all that the window shows, under the given name.
take_picture() {
    sleep 0.5
    "$screenshot" "$window" "$work/$1.png"
}

# The two pictures of the window with the given names must be the same,
# pixel for pixel, or with a number given their rows above that one.
expect_same_picture() {
    python3 - "$work/$1.png" "$work/$2.png" "${4:-}" <<'EOF' || { echo "FAIL: $3"; exit 1; }
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

one, other = (GdkPixbuf.Pixbuf.new_from_file(name) for name in sys.argv[1:3])
width, height = one.get_width(), one.get_height()
if (width, height) != (other.get_width(), other.get_height()):
    sys.exit(f"the window is {width}x{height} in one picture and {other.get_width()}x{other.get_height()} in the other")
if sys.argv[3]:
    height = int(sys.argv[3])
channels, stride, there = one.get_n_channels(), one.get_rowstride(), other.get_rowstride()
data, theirs = one.get_pixels(), other.get_pixels()
differ = [(x, y) for y in range(height)
          if data[y * stride : y * stride + width * channels] != theirs[y * there : y * there + width * channels]
          for x in range(width)
          if data[y * stride + x * channels : y * stride + (x + 1) * channels]
          != theirs[y * there + x * channels : y * there + (x + 1) * channels]]
if differ:
    xs, ys = zip(*differ)
    sys.exit(f"{len(differ)} pixels differ, between {min(xs)},{min(ys)} and {max(xs)},{max(ys)}")
EOF
}

# Looks in the picture of the window with the given name for the status line
# saying that a volume could not be shown, which it does in white on red.
# Prints how many rows of the picture are that red for half their width or
# more, the first of those rows, and how many pixels of the writing they
# have: those between the ends of the red that are not red.
failure_seen() {
    python3 - "$work/$1.png" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
width, height = pixbuf.get_width(), pixbuf.get_height()
red = (192, 28, 40)
rows, writing = [], 0
for y in range(height):
    pixels = [tuple(data[y * stride + x * channels : y * stride + x * channels + 3]) for x in range(width)]
    if 2 * pixels.count(red) >= width:
        rows.append(y)
        writing += width - pixels.index(red) - pixels[::-1].index(red) - pixels.count(red)
print(len(rows), rows[0] if rows else height, writing)
EOF
}

# Looks at both slice views in a screenshot of the window at its opening
# size, for the middle slices of the volume of 30 x 20 x 24 voxels in the
# given .raw file at neutral brightness and contrast. The slices are at the
# most whole pixels a voxel at which both fit their image areas, and in the
# middle of them. Prints how many pixels of the two slices do not have their
# voxel's grey, which a pixel under a crosshair does not, then how many
# pixels along the top and bottom of the slices are not the outline's, then
# how many pixels are missing from the marks of the other view's slice.
other_seen() {
    local axial_x coronal_x
    pane_of axial "$open_w"
    axial_x=$pane_x
    pane_of coronal "$open_w"
    coronal_x=$pane_x
    sleep 0.5
    "$screenshot" "$window" "$work/shot.png"
    python3 - "$work/shot.png" "$1" "$axial_x" "$coronal_x" "$pane_w" $((open_h - strip)) "$border" <<'EOF'
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

pixbuf = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1])
data, channels, stride = pixbuf.get_pixels(), pixbuf.get_n_channels(), pixbuf.get_rowstride()
with open(sys.argv[2], "rb") as raw:
    voxels = raw.read()
axial_x, coronal_x, width, area_height, pane_y = (int(arg) for arg in sys.argv[3:8])
nx, ny, nz = 30, 20, 24
zoom = min(width // nx, area_height // max(ny, nz))
outline = (80, 80, 80)
mark = (255, 191, 0)

def pixel(x, y):
    return tuple(data[y * stride + x * channels : y * stride + x * channels + 3])

wrong = unlined = unmarked = 0
# The axial slice has y down, and the coronal slice z up. Each is marked at
# the row where the other's middle slice cuts through it.
for pane_x, rows, mark_row, voxel in (
        (axial_x, ny, ny // 2, lambda x, row: voxels[x + nx * (row + ny * (nz // 2))]),
        (coronal_x, nz, nz - 1 - nz // 2, lambda x, row: voxels[x + nx * (ny // 2 + ny * (nz - 1 - row))])):
    left = pane_x + (width - nx * zoom) // 2
    top = pane_y + (area_height - rows * zoom) // 2
    for y in range(rows * zoom):
        for x in range(nx * zoom):
            wrong += pixel(left + x, top + y) != (voxel(x // zoom, y // zoom),) * 3
    for x in range(nx * zoom):
        unlined += (pixel(left + x, top - 1) != outline) + (pixel(left + x, top + rows * zoom) != outline)
    for y in range(mark_row * zoom, (mark_row + 1) * zoom):
        for x in list(range(-6, 0)) + list(range(nx * zoom, nx * zoom + 6)):
            unmarked += pixel(left + x, top + y) != mark
print(wrong, unlined, unmarked)
EOF
}

start_viewer 2100x1000 "$work/volumes/phantom.raw"
expect_opened 16
# The pointer is over the axial view, where the file picker comes up over it
# with the empty part of its list. With no window manager, the picker's list
# has the keyboard only while the pointer is over the picker.
point_at axial 300 600
take_picture phantom

# The volume on screen is left darker, with more contrast, on other slices
# and turned. Its coronal view has a crosshair, on the slice that the volume
# opened next has in the middle.
xdotool key Left Left Left bracketright bracketright
click_voxel axial 28 10
xdotool key Up Up Up
solid_drag 1 0 0 -200 100
xdotool mouseup 1
point_at axial 300 600
expect_slices 24 11
take_picture changed

# O without Ctrl opens nothing.
xdotool key o
sleep 0.5
expect_windows 1 "after O without Ctrl"

# The picker closed without a file leaves everything as it is.
open_picker
expect_windows 2 "after Ctrl+O"
xdotool key Escape
expect_windows 1 "after Escape in the file picker"
take_picture cancelled
expect_same_picture changed cancelled "closing the file picker without a file changed what the window shows"

# A volume the viewer cannot show closes the picker as well, and no other
# window comes up. The volume on screen stays as it is, and the status line
# at the bottom of the window says why in white on red, in the room it has.
open_picker
xdotool key Home Return
expect_windows 1 "after choosing a volume it cannot show"
expect_slices 24 11
take_picture failed
read -r failure_rows failure_top failure_writing < <(failure_seen failed)
echo "volume that cannot be shown: $failure_rows rows of the status line red from row $failure_top of $open_h, with $failure_writing pixels of writing"
[ "$failure_rows" -ge 10 ] && [ "$failure_writing" -ge 1000 ] && [ "$failure_top" -ge $((open_h - 40)) ] ||
    { echo "FAIL: the status line does not say in white on red that the volume could not be shown"; exit 1; }
expect_same_picture changed failed "a volume that could not be shown changed the window above the status line" "$failure_top"

# Escape takes the message away and does no more: the viewer stays, and the
# status line is as it was.
xdotool key Escape
sleep 0.5
kill -0 "$viewer_pid" 2>/dev/null ||
    { echo "FAIL: Escape quit the viewer while the status line said that a volume could not be shown"; exit 1; }
take_picture dismissed
expect_same_picture changed dismissed "the window is not as it was once Escape took away the message about a volume that could not be shown"

# The picker opens again in the folder of the volume that could not be shown.
# With the message back in the status line, any other use of the viewer
# takes it away as well, here opening the picker once more.
open_picker
xdotool key Home Return
expect_windows 1 "after choosing a volume it cannot show again"
take_picture failed
[ "$(failure_seen failed | cut -d ' ' -f 1)" -ge 10 ] ||
    { echo "FAIL: the status line does not say that the volume could not be shown the second time"; exit 1; }
open_picker
xdotool key Escape
expect_windows 1 "after Escape in the file picker, with a volume it cannot show before"
take_picture reconsidered
expect_same_picture changed reconsidered "the window is not as it was once the picker was opened after a volume that could not be shown"

# The volume chosen now is shown as it is when the viewer starts on it: on
# its middle slices, with neutral brightness and contrast, with no crosshair
# and turned the way the 3D view opens. The window keeps its size.
open_picker
xdotool key Home Down Down Return
expect_windows 1 "after choosing a volume"
expect_title "other.raw - coronal 11 of 20, axial 13 of 24"
[ "$(window_width)" -eq "$open_w" ] ||
    { echo "FAIL: the window changed its width with the volume, from $open_w to $(window_width)"; exit 1; }
read -r wrong unlined unmarked < <(other_seen "$work/volumes/other.raw")
echo "volume opened with Ctrl+O: $wrong pixels of its slices wrong, $unlined missing from their outlines, $unmarked from their marks"
[ "$wrong" -eq 0 ] ||
    { echo "FAIL: $wrong pixels of the slices do not show the middle slices of the volume opened"; exit 1; }
[ "$unlined" -eq 0 ] && [ "$unmarked" -eq 0 ] ||
    { echo "FAIL: the slices of the volume opened lack $unlined pixels of their outlines and $unmarked of their marks"; exit 1; }
take_picture opened

# The 3D view has the volume's two blocks, the white one on the left as it
# is in the slices.
read -r white white_x white_y grey grey_x grey_y _ stray coloured _ < <(solid_seen $((open_h - strip)))
echo "3D view of the volume opened: white block $white pixels around $white_x,$white_y, grey block $grey pixels around $grey_x,$grey_y"
[ "$white" -ge 10000 ] && [ "$grey" -ge 10000 ] && [ $((grey_x - white_x)) -ge 100 ] &&
    [ "$stray" -eq 0 ] && [ "$coloured" -eq 0 ] ||
    { echo "FAIL: the 3D view should show the white block left of the grey one, it has $white and $grey pixels of them around $white_x,$white_y and $grey_x,$grey_y"; exit 1; }

# The sliders, the keys and the wheel go through the slices the volume has.
expect_handle "with the volume opened on its middle slice" 52
xdotool key End
expect_title "other.raw - coronal 11 of 20, axial 24 of 24"
expect_handle "on the last slice of the volume opened" 100
xdotool key Up
scroll_smooth coronal 3
expect_title "other.raw - coronal 8 of 20, axial 24 of 24"

# The picker opens again in the folder that volume was picked from. The
# phantom opened again from the last file in the list is as it was when the
# viewer started.
open_picker
xdotool key End Return
expect_windows 1 "after choosing the phantom"
expect_slices 21 21
take_picture reopened
expect_same_picture phantom reopened "the phantom opened with Ctrl+O is not shown as it was when the viewer started"

# Drags the files given from a window of their own under the viewer's, as
# from a file manager, and drops them at the given place on the screen, which
# the viewer's window has the top left corner of.
drop_files() {
    local x=$1 y=$2 source step
    shift 2
    XDG_CONFIG_HOME=$work/config GSETTINGS_BACKEND=memory "$drag_source" 20 780 "$@" &
    source=$!
    timeout 15 xdotool search --sync --onlyvisible --name '^drag source$' >/dev/null ||
        { echo "FAIL: the window to drag files from did not appear"; exit 1; }
    xdotool mousemove 60 820
    sleep 0.2
    xdotool mousedown 1
    for step in $(seq 10); do
        xdotool mousemove $((60 + (x - 60) * step / 10)) $((820 + (y - 820) * step / 10))
        sleep 0.05
    done
    sleep 0.3
    xdotool mouseup 1
    sleep 0.5
    kill "$source"
    wait "$source" 2>/dev/null || true
}

# No file picker may be on screen.
expect_no_picker() {
    local pickers
    sleep 0.5
    pickers=$(xdotool search --onlyvisible --name '^Open a volume$' | wc -l) || true
    [ "$pickers" -eq 0 ] || { echo "FAIL: the file picker is on screen $1"; exit 1; }
}

# A file dropped on the window is opened as one chosen in the picker is, and
# no picker comes up. The phantom is left darker and on other slices, and the
# volume dropped on it, a copy in a folder that has nothing else, is shown
# just as it was when the picker opened it.
mkdir "$work/elsewhere"
cp "$work/volumes/other.raw" "$work/volumes/other.json" "$work/elsewhere"
xdotool key Left Left Up Up
drop_files 300 300 "$work/elsewhere/other.raw"
expect_title "other.raw - coronal 11 of 20, axial 13 of 24"
expect_no_picker "after a file was dropped on the window"
point_at axial 300 600
take_picture dropped
expect_same_picture opened dropped "a volume dropped on the window is not shown as it is when the picker opens it"

# The picker opens next in the folder of the file dropped, whose first file
# is the volume's other one.
open_picker
xdotool key Home Return
expect_title "other.json - coronal 11 of 20, axial 13 of 24"
take_picture before

# A file dropped that cannot be shown leaves the volume on screen as it is,
# and the status line says why.
drop_files 1600 300 "$work/volumes/16bit.json"
point_at axial 300 600
take_picture failed
read -r failure_rows failure_top _ < <(failure_seen failed)
[ "$failure_rows" -ge 10 ] ||
    { echo "FAIL: the status line does not say that the volume dropped could not be shown"; exit 1; }
expect_same_picture before failed "a volume dropped that could not be shown changed the window above the status line" "$failure_top"
expect_no_picker "after a file that cannot be shown was dropped on the window"

# Of the two files of a volume dropped together the first is opened, and the
# message goes with it.
drop_files 200 300 "$work/volumes/phantom.json" "$work/volumes/phantom.raw"
expect_title "phantom.json - coronal 21 of 40, axial 21 of 40"
take_picture both
[ "$(failure_seen both | cut -d ' ' -f 1)" -eq 0 ] ||
    { echo "FAIL: the status line still says that a volume could not be shown, after one dropped that could"; exit 1; }

# A drop on the window beside the picker, while that is open, closes it.
open_picker
drop_files 200 300 "$work/volumes/other.raw"
expect_title "other.raw - coronal 11 of 20, axial 13 of 24"
expect_no_picker "after a file was dropped on the window beside it"
stop_viewer

# The volume opened with Ctrl+O was shown just as the viewer shows it when
# it starts on it, in a window of that size. Here it starts on the copy of
# the volume in the folder that has nothing else.
start_viewer 2100x1000 "$work/elsewhere/other.raw"
resize "$open_w" "$open_h"
point_at axial 300 600
take_picture started
expect_same_picture opened started "a volume opened with Ctrl+O is not shown as it is when the viewer starts on it"

# The picker opens in the folder a volume was last picked from, here by the
# drop, which the viewer has kept from the run before, and not in the folder
# of the volume on screen: the last file there is the phantom's.
open_picker
xdotool key End Return
expect_windows 1 "after choosing the last file in the folder a volume was last picked from"
expect_slices 21 21
stop_viewer

echo "PASS: window test${skipped:+, without $skipped: xset is not installed}"
