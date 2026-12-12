<p align="center">
  <img src="Focal/Assets.xcassets/FocalMark.imageset/focal.svg" width="128" height="128" alt="Focal logo">
</p>

<h1 align="center">Focal</h1>

<p align="center">A native photo viewer and non-destructive editor for macOS 14 and later.</p>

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
- **Save edits.** Use ⌘Z and ⇧⌘Z for undo and redo. Each slider drag is one change. **Done** saves adjustments locally, including any pending crop. **Cancel** restores the state at the start of the editing session. Choose **Revert to Original** and click **Done** to clear saved edits.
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

## Verification

Measured on Apple silicon with macOS 27.2.1. The signed Release app was opened from Finder both while running and after quitting. The live checks covered canceling and granting folder access, natural sibling navigation, editing and exporting a copy, reopening the indexed library, and removing its source. The original and exported files were present after removal.

| Measurement | Result |
| --- | ---: |
| Warm launch of the signed app with 100,004 indexed paths, from the Launch Services request to launch completion | 287 ms |
| Initial index of 100,000 JPEG paths across 100 folders | 3.65 s |
| Reopen to first 128 cached records during background reconciliation | 6.81 ms |
| Peak resident memory during the physical archive test | 118 MiB |
| Warm catalog to first drawable thumbnail in a new grid window | 69 ms |
| Main-thread scroll and layout across 35 jumps in a 100,000-row grid | 5.16 ms median, 9.12 ms p95 |
| Peak resident memory in the grid and sidebar-resize test | 115 MiB |
| Oriented 48 MP JPEG to 320-pixel thumbnail and 2,048-pixel viewer preview | 11 ms and 86 ms |
| Rotate, crop, adjust, and export the 48 MP source to a 4,000 × 3,000 JPEG | 65 ms |

The indexing benchmark used hard-linked test JPEGs to exercise directory traversal. The scrolling benchmark used a seeded database and actual images for the sampled viewports. The image test used a generated 8,000 × 6,000 JPEG. Its peak resident memory was 405 MiB across fixture generation, decoding, editing, and export. A viewer round-trip test verified that the grid restores keyboard focus and its previous scroll position, and reveals the new selection after moving 50 photos in the viewer. Image tests also checked all eight EXIF orientations, edited output dimensions, source-byte preservation, and cache eviction. Runtime testing covered Apple silicon on macOS 27.2.1.
