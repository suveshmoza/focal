<p align="center">
  <img src="Focal/Assets.xcassets/FocalMark.imageset/focal.svg" width="128" height="128" alt="Focal logo">
</p>

<h1 align="center">Focal</h1>

<p align="center">A native photo viewer and editor for macOS 14 and later.</p>

![Focal’s photo library, folder viewer, color adjustments, timeline, and crop tools](docs/images/focal-preview.jpg)

## Getting started

Open `dist/Focal.app`. On the welcome screen, click **Choose Folders…** or drag one or more folders into the window. Focal remembers these folders and includes their subfolders. Your originals stay in place.

To view a single photo without adding its folder to the library, drag the photo into the window, click **Open a Photo…**, or use **Open With → Focal** in Finder.

## Using Focal

- **Library.** All Photos includes supported images in your chosen folders and subfolders, newest modification date first. Select a folder in the sidebar to filter. Use the toolbar slider to resize thumbnails. Control-click a folder and choose **Remove from Library** to remove its listing and preserve its files.
- **Browse by date.** Use **Years**, **Months**, or **All Photos** in the center of the toolbar. Select a year to jump to its months, then select a month to reveal its newest photo in the grid. The views use each file’s modification date and respect the selected folder.
- **Viewer.** Double-click a thumbnail, or select it and press Return. Left and Right follow the grid order when you open from the library. From Finder, they browse the immediate folder in natural filename order. For a folder outside your library, **Browse This Folder…** grants access for the viewing session. Escape returns to the library.
- **Zoom.** Use the − and + buttons, drag the slider, or pinch to zoom. Drag or scroll to pan. Press ⌘0 to fit the photo to the window or ⌘1 for actual pixels.
- **Photo info.** Click **Info** or press ⌘I to see the original dimensions, file details, and available camera settings. The sidebar updates as you browse. Press Escape once to close it and again to return to the library.
- **Motion.** Photos expand from the grid and return to the thumbnail of the last photo you viewed. The arrow keys and toolbar arrows switch photos without animation. Enable **Reduce Motion** in **System Settings → Accessibility → Display** to skip zoom and slide animations.
- **Adjust.** Press ⌘E to edit. Use the histogram and the Light and Color controls to adjust exposure, highlights, shadows, contrast, saturation, and warmth. Drag a slider or type a value. Click the reset arrow beside a changed value to clear it. Hold M or click **Compare** to see the original.
- **Crop.** Press ⌘K or select **Crop** to rotate, flip, and reframe. Choose a ratio and orientation or use **Freeform** for independent edges. Drag the frame to move it, resize it with the handles, or enter edge percentages. The bottom bar shows the output dimensions. Return applies the crop and Escape discards it. Reopen Crop to expand the last frame.
- **Save edits.** Use ⌘Z and ⇧⌘Z for undo and redo. Each slider drag is one change. Click **Done** to save your adjustments and any pending crop. Focal stores these edits on your Mac, separate from the original photo. **Cancel** restores the state at the start of the editing session. Choose **Revert to Original** and click **Done** to clear saved edits.
- **Export.** Press ⇧⌘E to save an edited JPEG or PNG at the source image’s resolution after cropping. Focal protects the original, including when another path points to the same file.
- **Files and storage.** The viewer handles JPEG, HEIC/HEIF, PNG, TIFF, and WebP still photos. Focal keeps folder bookmarks, a SQLite index, and edit recipes inside its sandbox. It loads thumbnails on demand and caps the persistent thumbnail cache at 256 MiB. The app uses Apple frameworks and system SQLite.

## Build and test

Open `Focal.xcodeproj` and run the **Focal** scheme, or run these commands from this directory. The Release build uses local ad-hoc signing and includes Apple silicon and Intel binaries. The checked-in project was built with Xcode 27.2.

| Command | Result |
| --- | --- |
| `make app` | Build and verify the sandboxed Release bundle at `dist/Focal.app`. |
| `make check` | Test imaging, indexing, live filesystem changes, viewer navigation and zoom, edit persistence, and grid selection after sidebar reflow. |
| `make benchmark` | Create an isolated 100,000-file archive, time indexing and reopening, and measure grid scrolling and memory. |
| `make launch-check` | With the built app closed, time its next launch against your current library. |
| `make volume-check` | Disconnect and reconnect a temporary disk image and verify the offline index survives. |

Run the checks from a logged-in Mac desktop so AppKit, security-scoped bookmarks, and the system image codecs are available. The test executables create and clean up temporary fixtures.

## Benchmark

**Measured on**

```text
Device    MacBook Air (Mac16,12)
Chip      Apple M4
CPU       10 cores (4 performance, 6 efficiency)
Memory    24 GB
macOS     27.2.1
Xcode     27.2
Commit    5a0e65a
Date      December 12, 2026
```

The universal Release build passed signature verification with App Sandbox enabled. All six automated test suites and the disk image reconnection check passed on Apple silicon.

### Performance

Each result is the median of three runs. The launch check used the Mac’s current library. The archive, grid, and image benchmarks used separate test data.

| Measurement | Result |
| --- | ---: |
| Launch Services request to Release app launch completion | 258.6 ms |
| Initial index of 100,000 JPEG paths across 100 folders | 3.394 s |
| First 128 cached records after reopening the archive | 2.46 ms |
| Full background scan after reopening the archive | 2.206 s |
| First drawable thumbnail after opening a cached 100,000-row catalog in a new window | 63 ms |
| Main-thread scrolling and layout across 35 grid jumps per run | 4.11 ms median, 7.89 ms p95 |
| Decode a 48 MP JPEG to a 240 × 320 thumbnail | 9 ms |
| Decode the same JPEG to a 1,536 × 2,048 viewer preview | 79 ms |
| Rotate, crop, adjust exposure, export a JPEG, and verify its 4,000 × 3,000 dimensions | 48 ms |

The archive used hard-linked JPEGs. The grid used a seeded database with PNGs in the sampled viewports. Scroll timings exclude asynchronous thumbnail decoding. The image suite generated an 8,000 × 6,000 JPEG with EXIF rotation.

Median peak resident memory was **117.2 MiB** for the archive test, **116.8 MiB** for the grid and sidebar resize test, and **406.3 MiB** for the image suite, including fixture generation. To reproduce the image timings and memory measurement, run `/usr/bin/time -l .build/checks/images` after `make check`.

### Functional checks

- **Library.** Overlapping folders showed each photo once. Disconnecting a temporary disk image preserved the index. Remounting it at the same path restored access.
- **Grid and viewer.** Returning from the viewer restored keyboard focus and scroll position. After moving 50 photos ahead, the grid revealed the new selection. Tests also covered zoom, crop gestures, and sidebar resizing.
- **Imaging.** Tests covered all eight EXIF orientations, edit persistence, export dimensions, metadata, cache eviction, and byte-for-byte preservation of the original.
- **Earlier manual Finder checks.** Opening a photo worked with Focal running or closed. Checks covered granting and canceling folder access, browsing in filename order, editing, exporting, and reopening the library. Removing the folder left both the original and exported copy on disk.
