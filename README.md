# Scientific volume viewer

fixtures/phantom.raw and phantom.json contain a small unsigned-byte volume with two geometric shapes.

## Viewer

```sh
make run    # builds build/volume-viewer and opens fixtures/phantom.raw
```

The window shows three views of the volume side by side: a coronal slice on the left, an axial slice in the middle, and on the right the whole volume in 3D, which a drag turns. It opens on the middle slice of each slice view, where the sphere and the box are both visible, and with both in sight in the 3D view. The axial slice has x across and y down. The coronal slice has x across, as the axial one does, and z up, so the first axial slice is its bottom row and the last its top row.

Clicking in either slice moves the other view to its slice through the row clicked: a click in the axial slice goes to the coronal slice at that height of it, and a click in the coronal slice to the axial slice at that height. The view clicked in stays where it is. With the button held down the other view follows the pointer, and stays on its first or last slice while the pointer is above or below the slice. Clicks in the black margin around a slice do nothing.

The click also leaves a small crosshair in the other view on the voxel clicked: four short amber arms with a black edge, above, below and to either side of the voxel, which they leave uncovered. Unlike everything else drawn around the slices the arms lie over the voxels next to the one clicked, within nine pixels of it. The crosshair stays on that voxel until the next click or drag, in either view, which moves it to the voxel clicked then; there is only ever one. It shows only while its view is on the slice the voxel is in, so stepping that view away takes it out of sight and stepping back brings it back, and it stays put when the view clicked in moves on. Nothing of it is drawn in the margin.

Each slice has a short amber mark in the margin at either end of the row where the other view's slice cuts through it, as tall as that row of voxels. The marks move as the other view does, however it is moved.

Both slices are drawn at the same scale. Each of the three views has a third of the window, less a border three pixels wide around each view, and each slice always fits inside its third whole, never cropped. Every voxel is drawn the same whole number of screen pixels across, the most at which both slices fit, so the slices grow in steps as the window does; each is centred in its third, and whatever is left over is black margin around it. A thin dim grey outline in the margin marks each slice's edge, which a black background would otherwise lose against the black around it. The outline and the marks are drawn outside the slice and cover no voxel, so a side of a slice that reaches the edge of its third has no line, and a slice as wide as its third has no marks. The window opens with 8 pixels of margin on every side of each slice, with the whole outlines in view, and with the slices at 16 pixels a voxel for the phantom or as many as the screen has room for; that margin is not kept when the window is resized. Voxels are square when the volume's spacing is the same along all three axes, and otherwise the whole numbers of pixels nearest their shape. Only a window with less than one pixel for each voxel shrinks the slices further, to keep them whole.

| Keys | Action |
| --- | --- |
| Up / Down, Page Up / Page Down, scroll wheel | Next / previous slice of the view under the pointer |
| Right / Left | Brighter / darker |
| ] / [, or } / { | More / less contrast |
| R | Reset brightness and contrast |
| Home / End | First / last slice of the view under the pointer |
| Click or drag in a slice | Move the other view to the slice through that row, and put its crosshair on the voxel clicked |
| Drag or click the slider under a slice | Go straight to a slice of that view |
| Drag in the 3D view | Turn the volume |
| T | Turn the volume in the 3D view back to the way it opened |
| Q, Esc | Quit |

The slice keys and the wheel go through the slices of the view the pointer is over, counting its slider and its caption, or of the view it was over last when it is over neither. When the window opens that is the view under the pointer, or the axial view if the pointer is elsewhere. The 3D view has no slices: with the pointer over it the keys stay with the slice view the pointer was over last, and the wheel does nothing.

The view the keys step is marked by the border around its image, slider and caption, which is in the desktop theme's highlight colour, blue by default; the other slice view's border is blank, and the 3D view never has one. The caption under the 3D view says how to turn the volume, with a drag, and how to turn it back, with T. The caption under each slice view gives its name and its slice's number, and the caption of the view the keys step is in bold with (↑↓) after it. Brightness and contrast are the same for all three views.

The thin slider under each slice runs from that view's first slice on the left to its last on the right. It follows the slice however it is changed, and the caption under it gives the slice's number as it is dragged. A click beside the handle goes to the slice at that place whether or not the desktop has that behaviour turned on for sliders. The sliders never take the keyboard, so the keys above work the same after using one, and the wheel steps slices over them as over the images.

Holding Up, Down, Page Up or Page Down keeps stepping, about 25 slices a second after a short pause, until the key is released or the first or last slice is reached. A held key stays with the view it was pressed over, wherever the pointer goes meanwhile. Holding Left or Right keeps stepping the brightness the same way, and holding [ or ] the contrast, until the key is released or the setting is at its limit. These go slower, 8 steps a second, so that a hold can be ended on a chosen step: neutral to either limit takes about a second and a half. The viewer times this itself, so it does not depend on the desktop's key repeat setting.

One notch of the scroll wheel is one slice, however the wheel reports it. Trackpads and high-resolution wheels send a notch in many small parts, which the viewer adds up for each view, so a two-finger swipe moves one slice for each notch's worth of distance rather than one for each part.

Brightness and contrast each have 10 steps either side of neutral, shown in the line at the bottom of the window. Neither ever clips, and black stays black at every setting. Brighter leaves black black and white white and lifts the greys between them, the midtones most: the brightest setting takes mid-grey to 75%, in steps of about the same size. Darker scales everything towards black, and the darkest setting dims white to mid-grey. Less contrast pulls the greys down towards black, the brighter ones further, so that they crowd together against the dark background and none of them rises; the lowest setting dims white to 80%. Highest contrast is an S-curve. Every one of these curves keeps rising from black to white, so the sphere, the box and the background stay distinct at every setting.

### 3D view

The 3D view shows the volume from outside as solid shapes. Whatever is brighter than a quarter of the way from the volume's darkest value to its brightest is solid, and the rest is seen through: the phantom shows its sphere and its box, and nothing of the background around them. A shape that is nearer hides what is behind it, and a shape that reaches the side of the volume ends there in a flat face.

Dragging in the view with the left button turns the volume with the pointer, as a ball around it would turn: its near side goes the way the pointer does, about half as far, so that a drag across the whole view is a sixth of a turn, 60 degrees, and a small movement makes a small turn. The volume follows while the button is down, wherever the pointer goes, the slices and the rest of the screen included. T turns it back to the way it opened, wherever the pointer is, and nothing else does, so that no click in the view can undo a turn by accident: seen from in front, as in the coronal slice, with x across and z up, but from a little to the right and from further above, where the sphere is on the left and the box on the right with black between them, and the three sides of the box that are in sight are three different greys. Turning the volume moves no slice. T leaves the brightness and contrast as they are, and R leaves the volume turned as it is.

The light is fixed: it stays above the viewer's left shoulder, 25 degrees off the line of sight, while the volume turns under it. A surface is lit by how far it faces the light and not at all where it faces away, so the sphere is brightest up and to the left of its middle and darkest at its lower right rim, whichever way the volume is turned, and the sides of the box change grey as they turn towards the light and away from it. The light is dim: where a surface faces it squarely the shape has 95% of the grey it has in the slices, at the same brightness and contrast, and where it faces away 55%. The light is that near the line of sight so that it falls on most of what is in sight; from further round, more of the box's sides would face away from it and be the same dark grey. As it is, the box does not flatten into a patch of one grey as it turns: wherever two of its sides are well in sight, either they differ in grey or the edge between them stands out from both. The shading still leaves every part of the sphere brighter than any part of the box, and every part of the box clear of the black background, from every side and at every brightness and contrast. The surfaces lie where the values between neighbouring voxels pass the quarter mark, so they follow the voxels' steps; the shading is smoothed over the voxels around, and the edges of the shapes are softened by a pixel.

Thin grey lines mark the edges of the volume. The three that meet at the corner farthest from the viewer are dimmer, and the shapes hide them where they pass behind. The three that meet at the corner nearest the viewer are left out, as they would cross in front of the shapes, so the volume looks like a box with its near sides off. In the bottom left corner three short arms labelled x, y and z point the way the volume's axes run as it is turned.

The volume is drawn as large as lets it turn every way inside the view with 8 pixels to spare, which is smaller than in the slices: what has to fit is its diagonal. Where the volume's spacing differs along its axes, its shape in the 3D view follows the spacing. A picture that takes more than 25 milliseconds to draw, of a large volume or in a large window, is drawn coarser while a drag is turning it, and whole again when the pointer rests or the button comes up.

To open another volume, pass its `.raw` file (with a `.json` of the same name beside it) or the `.json` itself: `build/volume-viewer path/to/volume.raw`. Only `uint8` volumes are supported.

`make test` runs the loader, scroll and 3D drawing tests and a headless check that starts the viewer under Xvfb, screenshots the window, and drives brightness, contrast, drags and the T key in the 3D view, resizing, slice stepping in both slice views, the slice sliders, clicks and drags in each slice that move the other view and its crosshair, and held slice, brightness and contrast keys with xdotool. It starts the viewer once more on a small screen to see that the window opens within it. Xvfb has no trackpad, so the check loads a small GTK module (`tests/scroll_inject.c`) into the viewer to hand it a trackpad's scroll events. The screenshots are taken by a small GDK program (`tests/screenshot.c`) built along with the tests, so no screenshot tool has to be installed. Besides the GTK 3 development files, the check needs Xvfb, xdotool, xset and Python 3 with the GObject introspection bindings for GdkPixbuf.

## Environment

The Linux desktop environment has GTK 3, Cairo and SDL2 development files. Xvfb and xdotool are installed for headless interaction tests.
