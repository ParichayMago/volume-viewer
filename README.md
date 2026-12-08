# Scientific volume viewer

fixtures/phantom.raw and phantom.json contain a small unsigned-byte volume with two geometric shapes.

## Viewer

```sh
make run    # builds build/volume-viewer and opens fixtures/phantom.raw
```

The window shows two slices of the volume side by side: a coronal slice on the left and an axial slice on the right. It opens on the middle slice of each, where the sphere and the box are both visible. The axial slice has x across and y down. The coronal slice has x across, as the axial one does, and z up, so the first axial slice is its bottom row and the last its top row.

Clicking in either slice moves the other view to its slice through the row clicked: a click in the axial slice goes to the coronal slice at that height of it, and a click in the coronal slice to the axial slice at that height. The view clicked in stays where it is. With the button held down the other view follows the pointer, and stays on its first or last slice while the pointer is above or below the slice. Clicks in the black margin around a slice do nothing.

The click also leaves a small crosshair in the other view on the voxel clicked: four short amber arms with a black edge, above, below and to either side of the voxel, which they leave uncovered. Unlike everything else drawn around the slices the arms lie over the voxels next to the one clicked, within nine pixels of it. The crosshair stays on that voxel until the next click or drag, in either view, which moves it to the voxel clicked then; there is only ever one. It shows only while its view is on the slice the voxel is in, so stepping that view away takes it out of sight and stepping back brings it back, and it stays put when the view clicked in moves on. Nothing of it is drawn in the margin.

Each slice has a short amber mark in the margin at either end of the row where the other view's slice cuts through it, as tall as that row of voxels. The marks move as the other view does, however it is moved.

Both slices are drawn at the same scale. Each has half of the window, less a border three pixels wide around each view, and always fits inside its half whole, never cropped. Every voxel is drawn the same whole number of screen pixels across, the most at which both slices fit, so the slices grow in steps as the window does; each is centred in its half, and whatever is left over is black margin around it. A thin dim grey outline in the margin marks each slice's edge, which a black background would otherwise lose against the black around it. The outline and the marks are drawn outside the slice and cover no voxel, so a side of a slice that reaches the edge of its half has no line, and a slice as wide as its half has no marks. The window opens with 8 pixels of margin on every side of each slice, with the whole outlines in view, and with the slices at 16 pixels a voxel for the phantom or as many as the screen has room for; that margin is not kept when the window is resized. Voxels are square when the volume's spacing is the same along all three axes, and otherwise the whole numbers of pixels nearest their shape. Only a window with less than one pixel for each voxel shrinks the slices further, to keep them whole.

| Keys | Action |
| --- | --- |
| Up / Down, Page Up / Page Down, scroll wheel | Next / previous slice of the view under the pointer |
| Right / Left | Brighter / darker |
| ] / [, or } / { | More / less contrast |
| R | Reset brightness and contrast |
| Home / End | First / last slice of the view under the pointer |
| Click or drag in a slice | Move the other view to the slice through that row, and put its crosshair on the voxel clicked |
| Drag or click the slider under a slice | Go straight to a slice of that view |
| Q, Esc | Quit |

The slice keys and the wheel go through the slices of the view the pointer is over, counting its slider and its caption, or of the view it was over last when it is over neither. When the window opens that is the view under the pointer, or the axial view if the pointer is elsewhere.

The view the keys step is marked by the border around its image, slider and caption, which is in the desktop theme's highlight colour, blue by default; the other view's border is blank. The caption under each view gives its name and its slice's number, and the caption of the view the keys step is in bold with (↑↓) after it. Brightness and contrast are the same for both views.

The thin slider under each slice runs from that view's first slice on the left to its last on the right. It follows the slice however it is changed, and the caption under it gives the slice's number as it is dragged. A click beside the handle goes to the slice at that place whether or not the desktop has that behaviour turned on for sliders. The sliders never take the keyboard, so the keys above work the same after using one, and the wheel steps slices over them as over the images.

Holding Up, Down, Page Up or Page Down keeps stepping, about 25 slices a second after a short pause, until the key is released or the first or last slice is reached. A held key stays with the view it was pressed over, wherever the pointer goes meanwhile. Holding Left or Right keeps stepping the brightness the same way, and holding [ or ] the contrast, until the key is released or the setting is at its limit. These go slower, 8 steps a second, so that a hold can be ended on a chosen step: neutral to either limit takes about a second and a half. The viewer times this itself, so it does not depend on the desktop's key repeat setting.

One notch of the scroll wheel is one slice, however the wheel reports it. Trackpads and high-resolution wheels send a notch in many small parts, which the viewer adds up for each view, so a two-finger swipe moves one slice for each notch's worth of distance rather than one for each part.

Brightness and contrast each have 10 steps either side of neutral, shown in the line at the bottom of the window. Neither ever clips, and black stays black at every setting. Brighter leaves black black and white white and lifts the greys between them, the midtones most: the brightest setting takes mid-grey to 75%, in steps of about the same size. Darker scales everything towards black, and the darkest setting dims white to mid-grey. Less contrast pulls the greys down towards black, the brighter ones further, so that they crowd together against the dark background and none of them rises; the lowest setting dims white to 80%. Highest contrast is an S-curve. Every one of these curves keeps rising from black to white, so the sphere, the box and the background stay distinct at every setting.

To open another volume, pass its `.raw` file (with a `.json` of the same name beside it) or the `.json` itself: `build/volume-viewer path/to/volume.raw`. Only `uint8` volumes are supported.

`make test` runs the loader and scroll tests and a headless check that starts the viewer under Xvfb, screenshots the window, and drives brightness, contrast, resizing, slice stepping in both views, the slice sliders, clicks and drags in each slice that move the other view and its crosshair, and held slice, brightness and contrast keys with xdotool. It starts the viewer once more on a small screen to see that the window opens within it. Xvfb has no trackpad, so the check loads a small GTK module (`tests/scroll_inject.c`) into the viewer to hand it a trackpad's scroll events. The screenshots are taken by a small GDK program (`tests/screenshot.c`) built along with the tests, so no screenshot tool has to be installed. Besides the GTK 3 development files, the check needs Xvfb, xdotool, xset and Python 3 with the GObject introspection bindings for GdkPixbuf.

## Environment

The Linux desktop environment has GTK 3, Cairo and SDL2 development files. Xvfb and xdotool are installed for headless interaction tests.
