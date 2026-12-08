# Scientific volume viewer

fixtures/phantom.raw and phantom.json contain a small unsigned-byte volume with two geometric shapes.

## Viewer

```sh
make run    # builds build/volume-viewer and opens fixtures/phantom.raw
```

The window opens on the middle axial slice, where the sphere and the box are both visible. The whole slice always fits inside the window and is never cropped. Every voxel is drawn the same whole number of screen pixels across, the most that fit, so the slice grows in steps as the window does; it is centred, and whatever the window has left over is black margin around it. A thin dim grey outline in the margin marks the slice's edge, which a black background would otherwise lose against the black around it; it is drawn outside the slice and covers no voxel, so a side of the slice that reaches the window's edge has no line. The window opens 8 pixels larger than the slice on every side, with the whole outline in view; that margin is not kept when the window is resized. Voxels are square when the volume's x and y spacing are equal, and otherwise the whole numbers of pixels nearest their shape. Only a window with less than one pixel for each voxel shrinks the slice further, to keep it whole.

| Keys | Action |
| --- | --- |
| Up / Down, Page Up / Page Down, scroll wheel | Next / previous slice |
| Right / Left | Brighter / darker |
| ] / [, or } / { | More / less contrast |
| R | Reset brightness and contrast |
| Home / End | First / last slice |
| Drag or click the slider under the image | Go straight to a slice |
| Q, Esc | Quit |

The thin slider between the image and the status line runs from the first slice on the left to the last on the right. It follows the slice however it is changed, and the status line under it gives the slice's number as it is dragged. A click beside the handle goes to the slice at that place whether or not the desktop has that behaviour turned on for sliders. The slider never takes the keyboard, so the keys above work the same after using it, and the wheel steps slices over it as over the image.

Holding Up, Down, Page Up or Page Down keeps stepping, about 25 slices a second after a short pause, until the key is released or the first or last slice is reached. Holding Left or Right keeps stepping the brightness the same way, and holding [ or ] the contrast, until the key is released or the setting is at its limit. These go slower, 8 steps a second, so that a hold can be ended on a chosen step: neutral to either limit takes about a second and a half. The viewer times this itself, so it does not depend on the desktop's key repeat setting.

One notch of the scroll wheel is one slice, however the wheel reports it. Trackpads and high-resolution wheels send a notch in many small parts, which the viewer adds up, so a two-finger swipe moves one slice for each notch's worth of distance rather than one for each part.

Brightness and contrast each have 10 steps either side of neutral, shown in the line under the image. Neither ever clips, and black stays black at every setting. Brighter leaves black black and white white and lifts the greys between them, the midtones most: the brightest setting takes mid-grey to 75%, in steps of about the same size. Darker scales everything towards black, and the darkest setting dims white to mid-grey. Less contrast pulls the greys down towards black, the brighter ones further, so that they crowd together against the dark background and none of them rises; the lowest setting dims white to 80%. Highest contrast is an S-curve. Every one of these curves keeps rising from black to white, so the sphere, the box and the background stay distinct at every setting.

To open another volume, pass its `.raw` file (with a `.json` of the same name beside it) or the `.json` itself: `build/volume-viewer path/to/volume.raw`. Only `uint8` volumes are supported.

`make test` runs the loader and scroll tests and a headless check that starts the viewer under Xvfb, screenshots the window, and drives brightness, contrast, resizing, slice stepping, the slice slider and held slice, brightness and contrast keys with xdotool. Xvfb has no trackpad, so the check loads a small GTK module (`tests/scroll_inject.c`) into the viewer to hand it a trackpad's scroll events. The screenshots are taken by a small GDK program (`tests/screenshot.c`) built along with the tests, so no screenshot tool has to be installed. Besides the GTK 3 development files, the check needs Xvfb, xdotool, xset and Python 3 with the GObject introspection bindings for GdkPixbuf.

## Environment

The Linux desktop environment has GTK 3, Cairo and SDL2 development files. Xvfb and xdotool are installed for headless interaction tests.
