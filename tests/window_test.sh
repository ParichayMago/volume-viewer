#!/bin/bash
# Starts the viewer with no arguments on a private Xvfb display and checks
# that the window it opens already shows both shapes in an axial and a coronal
# slice side by side, then drives brightness, contrast, resizing, slice
# stepping, trackpad scrolling, the slice sliders, clicks and drags in either
# slice that move the other view and its crosshair, and held slice, brightness
# and contrast keys.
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

unset WAYLAND_DISPLAY

# Some desktops turn off the GTK setting that makes a click beside a slider's
# handle go to that place. The viewer runs with it off, the harder case: its
# slice sliders have to go there all the same.
mkdir -p "$work/config/gtk-3.0"
printf '[Settings]\ngtk-primary-button-warps-slider = false\n' >"$work/config/gtk-3.0/settings.ini"

# Starts the viewer on a screen of the given size and waits for its window.
start_viewer() {
    rm -f "$work/display"
    Xvfb -displayfd 3 -screen 0 "$1x24" -nolisten tcp 3>"$work/display" 2>/dev/null &
    xvfb_pid=$!
    for _ in $(seq 50); do
        [ -s "$work/display" ] && break
        sleep 0.1
    done
    export DISPLAY=":$(cat "$work/display")"

    XDG_CONFIG_HOME=$work/config GTK_MODULES=$scroll_inject SCROLL_INJECT_FILE=$work/scroll "$viewer" &
    viewer_pid=$!

    window=$(timeout 15 xdotool search --sync --onlyvisible --name 'phantom.raw' | head -n 1)
    [ -n "$window" ] || { echo "FAIL: no viewer window appeared"; exit 1; }
}

stop_viewer() {
    kill "$viewer_pid" "$xvfb_pid"
    wait "$viewer_pid" "$xvfb_pid" 2>/dev/null || true
    viewer_pid=
    xvfb_pid=
}

# The window title must name the given axial and coronal slices, in the
# order the views are in from left to right.
expect_slices() {
    local title want="phantom.raw - coronal $2 of 40, axial $1 of 40"
    for _ in $(seq 30); do
        title=$(xdotool getwindowname "$window")
        [ "$title" = "$want" ] && return 0
        sleep 0.1
    done
    echo "FAIL: window title is '$title', expected '$want'"
    exit 1
}

# Prints the number of the slice the window title names for the axial view,
# or for the view given.
slice_number() {
    xdotool getwindowname "$window" | sed -E "s/.* ${1:-axial} ([0-9]+) of .*/\\1/"
}

# Each view has half of the window's width, the coronal one on the left with
# the odd pixel, and a border 3 pixels wide around its image area, slider and
# caption. Sets pane_x and pane_w to where the given view's image area starts
# and how wide it is in a window of the given width. The image areas start
# one border down from the window's top.
border=3
pane_of() {
    if [ "$1" = coronal ]; then
        pane_x=$border
        pane_w=$((($2 + 1) / 2 - 2 * border))
    else
        pane_x=$((($2 + 1) / 2 + border))
        pane_w=$(($2 / 2 - 2 * border))
    fi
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
        { echo "FAIL: the $view slice is not centred in its half of a ${width}x${height} window, it is at $slice_x,$slice_y"; exit 1; }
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
# Each view has a square image area when the window opens, 8 pixels larger
# than its slice on every side, so the outlines are all there from the start,
# and its border around that. Sets open_w and open_h to the window's size and
# strip to the height of all that is above and below the image areas: the
# borders, the sliders, the captions and the status line, which keep their
# heights at every size.
expect_opened() {
    local zoom=$1 view
    expect_slices 21 21
    eval "$(xdotool getwindowgeometry --shell "$window" | grep -E '^(WIDTH|HEIGHT)=')"
    open_w=$WIDTH
    open_h=$HEIGHT
    strip=$((open_h - zoom * 40 - 16))
    [ "$open_w" -eq $((2 * (zoom * 40 + 16 + 2 * border))) ] && [ "$strip" -gt 0 ] ||
        { echo "FAIL: the window should open $((2 * (zoom * 40 + 16 + 2 * border))) pixels wide and taller than $((zoom * 40 + 16)), it is ${open_w}x${open_h}"; exit 1; }
    for view in axial coronal; do
        expect_fitted "$view" "$open_w" "$open_h" "$zoom"
        [ "$slice_x $slice_y" = "8 8" ] ||
            { echo "FAIL: the $view slice should open with 8 pixels of margin, it is at $slice_x,$slice_y"; exit 1; }
    done
    # The pointer is in the middle of the screen, which is over the axial view.
    expect_border axial "when the window opens"
}

# On a screen too small for both slices at 16 pixels a voxel the window opens
# with them at the most that the screen has room for, here 12, and not wider
# than the screen.
start_viewer 1024x768
expect_opened 12
stop_viewer

# With room for it, the slices open at 16 pixels a voxel.
start_viewer 1600x1000
expect_opened 16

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

# None of that may have moved the slices.
expect_slices 21 21
xdotool key r
for view in axial coronal; do
    read -r background box sphere < <(sample_shapes "$view")
    [ "$background $box $sphere" = "0 130 255" ] ||
        { echo "FAIL: R did not reset the greys of the $view slice, got $background $box $sphere"; exit 1; }
done

# Both slices stay whole inside their halves of a window of any shape,
# centred, at the most whole pixels a voxel that fit; the opening margin is
# not kept. In a wide window the image areas' height decides that. The second
# width leaves the views image areas of different widths.
wide_zoom=$(((500 - strip) / 40))
resize 1300 500
expect_both_fitted 1300 500 "$wide_zoom"
resize 1301 500
expect_both_fitted 1301 500 "$wide_zoom"

# In a tall window the width decides: 10 pixels a voxel fill each half of 812
# less its border exactly, with margins and outline above and below only and
# no room for marks, and are still the most that fit in 415. Nothing is
# cropped at the sides.
resize 812 700
for view in axial coronal; do
    expect_fitted "$view" 812 700 10
    [ "$slice_x" -eq 0 ] ||
        { echo "FAIL: the $view slice should span its half of an 812 pixel window within the border, it starts at $slice_x"; exit 1; }
done
resize 843 701
expect_both_fitted 843 701 10

resize "$open_w" "$open_h"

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
xdotool mousemove --window "$window" "$((slider_right + 60))" "$slider_y"
expect_slices 40 21
xdotool mouseup 1
expect_handle "the slider after a drag to its right end" 98
xdotool mousemove --window "$window" "$(slider_x 98)" "$slider_y"
xdotool mousedown 1
xdotool mousemove --window "$window" "$(slider_x 40)" "$slider_y"
# Past the left end the pointer is over the coronal view. GTK moves a dragged
# slider one movement late once the pointer is off it, which the many small
# movements of a real pointer hide; hence the two here.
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
xset r off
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
xdotool mousemove 1500 990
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
