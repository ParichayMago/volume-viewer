# Scientific volume viewer

fixtures/phantom.raw and phantom.json contain a small unsigned-byte volume with two geometric shapes.

## Viewer

```sh
make run    # builds build/volume-viewer and opens fixtures/phantom.raw
```

The window opens on the middle axial slice, where the sphere and the box are both visible. The slice always fills the window with square voxels, so when the window is not the slice's shape the overflowing edges are cropped equally on both sides.

| Keys | Action |
| --- | --- |
| Up / Down, Page Up / Page Down, scroll wheel | Next / previous slice |
| Right / Left | Brighter / darker |
| Shift+Right / Shift+Left | More / less contrast |
| R | Reset brightness and contrast |
| Home / End | First / last slice |
| Q, Esc | Quit |

Brightness and contrast each have 10 steps either side of neutral, shown in the line under the image. Neither ever clips: the brightest setting lifts black to mid-grey and the darkest dims white to mid-grey, lowest contrast keeps 60% of the grey range, and highest contrast is an S-curve. Voxel values that differ therefore never merge into one grey, so the sphere, the box and the background stay distinct at every setting.

To open another volume, pass its `.raw` file (with a `.json` of the same name beside it) or the `.json` itself: `build/volume-viewer path/to/volume.raw`. Only `uint8` volumes are supported.

`make test` runs the loader tests and a headless check that starts the viewer under Xvfb, screenshots the window, and drives brightness, contrast, resizing and slice stepping with xdotool.

## Environment

The Linux desktop environment has GTK 3, Cairo and SDL2 development files. Xvfb and xdotool are installed for headless interaction tests.
