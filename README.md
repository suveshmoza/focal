<p align="center">
  <img src="Focal/Assets.xcassets/FocalMark.imageset/focal.svg" width="128" height="128" alt="Focal logo">
</p>

<h1 align="center">Focal</h1>

<p align="center">A native photo viewer and editor for macOS 14 and later.</p>

![Focal’s photo library, folder viewer, color adjustments, timeline, and crop tools](docs/images/focal-preview.jpg)

## Install Focal

Focal runs on Intel and Apple silicon Macs with macOS 14 or later.

### Install from a disk image

1. Get `Focal-1.0-macOS.dmg` and `Focal-1.0-macOS.dmg.sha256` from the same trusted release. In their folder, run `shasum -a 256 -c Focal-1.0-macOS.dmg.sha256`. Stop if verification fails.
2. Open the disk image, drag **Focal** to **Applications**, then eject the disk.
3. Launch Focal from Applications. This build is signed locally and has no Apple notarization. If macOS blocks the first launch, confirm the source and follow [Apple’s instructions for opening a trusted app](https://support.apple.com/en-us/102445). A checksum verifies the file against the supplied digest. It cannot establish who produced it.

### Build from source

Use a Mac with the full Xcode toolchain and command-line tools. The local build requires no developer account.

```sh
git clone https://github.com/suveshmoza/focal.git
cd focal
make app
open dist/Focal.app
```

To update a manual installation, quit Focal and replace the copy in Applications. Keep your library and preferences in place. If macOS requests folder access after the update, choose the same folder again.

## Getting started

On the welcome screen, click **Choose Folders…** or drag one or more folders into the window. Focal remembers these folders and includes their subfolders. Your originals stay in place.

To view photos and videos without adding their folders to the library, drag them into the window, click **Open Files…**, or use **Open With → Focal** in Finder.

Focal opens JPEG, HEIC, HEIF (including `.hif`), PNG, TIFF, WebP, GIF, AVIF, JPEG XL, JPEG 2000, and BMP (including `.dib`). Video playback supports MOV, MP4, and M4V files with codecs your Mac can play. Choose **View → Filter → File Format** to see the formats available on your Mac.

## Using Focal

Right-click a photo for quick actions. While editing, choose **Done** or **Cancel** to return to these actions.

| Feature | How to use it | Shortcut |
| --- | --- | --- |
| Settings | Choose **Focal → Settings…** to change thumbnail size, filenames, viewer background, filmstrip visibility, and export defaults. | <kbd>⌘,</kbd> |
| Menu bar | Turn on **Show Focal in the menu bar** in **Settings → General**. Click the Focal icon to bring back a window, open files, or revisit up to five recent items. The icon stays available while Focal is running, even with all windows closed. | — |
| Thumbnail cache | Check disk usage or choose **Clear Cache** in **Settings → Library**. Above 256 MiB, Focal removes the oldest thumbnails until about 192 MiB remain. Clearing thumbnails leaves your library and edits intact. | — |
| Multiple windows | Choose **File → New Window** to browse independently. Right-click a sidebar item or photo selection and choose **Open in New Window** to open it alongside the current view. | <kbd>⌥⌘N</kbd> new window · <kbd>⌘Return</kbd> open selection |
| Photo library | Click **Add Folder…** to include a folder and its subfolders. Focal remembers your last folder or album, date view, sidebar visibility, and thumbnail size. | <kbd>⇧⌘O</kbd> |
| Camera RAW | Open a RAW file from a camera supported by your Mac. Look for the **RAW** badge in the grid or choose **View → Filter → File Format → RAW**. | — |
| Albums | Select photos and choose **File → New Album…**. Drag photos from other folders onto the album in the sidebar, or right-click them and choose **Add to Album**. | <kbd>⌘N</kbd> |
| Remove from Album | In an album, select photos and press Delete. They stay in your library and other albums. Right-click an album in the sidebar to rename or delete it. | <kbd>⌫</kbd> · <kbd>⌘Z</kbd> to undo removal |
| Browse by date | Choose **Years** or **Months** to jump to a date. Focal uses the capture date when available and the modification date otherwise. | — |
| Sort photos | In **All Photos**, choose **View → Sort By** to order by date taken, date modified, filename, or file size. Focal remembers the order. | — |
| Search filenames | Search an album, **Favorites**, a folder and its subfolders, or the entire library from **All Photos**. | <kbd>⌘F</kbd> |
| Search by metadata | Choose **Edit → Search by Metadata…** to combine camera, lens, ISO, original pixel dimensions, and capture date with the current search and filters. Check the match count before applying. | <kbd>⇧⌘F</kbd> |
| Filter photos | Choose **View → Filter** to combine favorites, edit status, file format, and orientation. Choose a checked option again to remove it, or select **Clear Filters**. | — |
| Finder tags | Click **Info** to see tags. Choose **View → Filter → Finder Tag** to filter the current view. Choose the same tag again to clear it. Add or change tags in Finder. | <kbd>⌘I</kbd> opens Info |
| Favorites | Select one or more library photos and press F, or click the heart in the viewer. Choose **Favorites** in the sidebar to see your picks. | <kbd>F</kbd> |
| Thumbnail names | Toggle **View → Show Filenames**. Hover over any thumbnail to see its name. | — |
| Select photos | Command-click individual photos or Shift-click a range. | <kbd>⌘A</kbd> selects all results |
| Browse photos | Double-click a thumbnail to follow the grid order, or press Return to browse only a group you selected. | <kbd>←</kbd> <kbd>→</kbd> |
| Videos | Open a thumbnail with a video badge. Use the player to play, pause, scrub, or adjust volume. Choose **View → Filter → File Format → Video** to see standalone clips. | <kbd>Space</kbd> plays or pauses |
| Live Photos | Click **Live** to play the motion clip and return to the still. Choose **View → Filter → File Format → Live Photos** to find pairs. | <kbd>Space</kbd> plays or stops |
| Animated GIF and WebP | Open a thumbnail with a play badge. Use the button below the photo to pause, resume, or replay. Autoplay follows your Mac’s animation and Reduce Motion settings. | <kbd>Space</kbd> |
| Edit a frame | Pause on a frame and choose **Edit Current Frame…**. Save a separate PNG to open it in the editor. For a WebP with an existing still edit, choose **Play Original** to see the animation. | <kbd>⌘E</kbd> |
| Filmstrip | Choose **View → Show Filmstrip**. Scroll over the strip or click a thumbnail to bring that photo to the center. | <kbd>⌥⌘S</kbd> |
| Immersive mode | Press Tab in the viewer to hide the controls. Browse with the arrow keys and zoom as usual. Press Tab or Escape to restore the previous layout. | <kbd>Tab</kbd> |
| Slideshow | Choose **View → Play Slideshow** to play selected photos or the current view in full screen. Move the pointer to change the timing, shuffle, or repeat. | <kbd>⌥⌘P</kbd> starts · <kbd>Space</kbd> pauses or resumes · <kbd>Esc</kbd> exits |
| Viewer background | Choose **View → Viewer Background** to use the system color, black, gray, or white behind a photo. | — |
| Open files | Open several files to browse the selection in filename order. For a single file, choose **Browse This Folder…** if prompted to see its neighbors. | <kbd>⌘O</kbd> |
| Open With | Right-click one photo and choose **Open With**. Open the original in another app or save a full-resolution PNG with your edits and open that copy. | — |
| Open Recent | Choose **File → Open Recent** to revisit a photo, including one you reached with the arrow keys. **Clear Menu** clears the history in both menus. | — |
| Rename | Choose **File → Rename…** and enter a new name. Focal keeps the extension and your edits. | — |
| Move to Trash | Move the selected originals to Trash immediately. For a batch, the bottom-right progress indicator counts files moved. Use Undo in the same window to restore the batch. | <kbd>⌘⌫</kbd> · <kbd>⌘Z</kbd> |
| Zoom and pan | Pinch or use the zoom slider. Drag to pan while zoomed in. | <kbd>⌘+</kbd> <kbd>⌘−</kbd> |
| Photo details | Click **Info** to see dimensions, file details, and camera settings. | <kbd>⌘I</kbd> |
| Light and color | Click **Edit** to adjust exposure, highlights, shadows, contrast, saturation, temperature, and tint in one sidebar. **Done** saves edits separately from the original. | <kbd>⌘E</kbd> · Hold <kbd>M</kbd> to compare with the original |
| Quick Rotate | Select one photo in the grid or viewer. Choose **Edit → Rotate Left** or **Rotate Right**. Use **Undo** to turn it back. | <kbd>⌘L</kbd> left · <kbd>⇧⌘L</kbd> right |
| Crop and straighten | In **Crop**, drag **Straighten** to level the horizon or enter an angle to the nearest 0.1°. Focal trims empty corners as you adjust. You can also rotate, flip, or reframe the photo. | <kbd>⌘K</kbd> |
| Copy Image | Select a photo and choose **Edit → Copy Image** to copy it at full resolution with saved edits. | <kbd>⌘C</kbd> |
| Drag photos out | Drag a selection or a photo fitted to the viewer into Finder or another compatible app. Focal copies unedited files as they are and saves edited photos as full-resolution PNGs. | — |
| Share | Choose **File → Share…** or use the viewer’s **Share** menu. Each photo is shared as its original file or a copy with your saved edits. | — |
| Export a copy | Choose **File → Export Edited Copy…** for JPEG, HEIC, PNG, TIFF, or lossless WebP. Set the maximum size and choose whether to include camera details and location. | <kbd>⇧⌘E</kbd> |
| Batch export | Select several photos and choose **File → Export**. Pick a destination folder and one set of options. Focal numbers duplicate filenames. Cancel to stop and keep completed copies. | <kbd>⇧⌘E</kbd> |
| Print | Select one photo or open it in the viewer. Choose **File → Print…** to preview the photo with saved edits, fitted to one page. | <kbd>⌘P</kbd> |
| Reveal in Finder | Choose **File → Reveal in Finder** to locate the selected originals. | <kbd>⌘R</kbd> |

Focal may ask for folder access before renaming or moving files. Removing a folder from the library leaves its files in place. If Undo can’t restore a photo, open Trash in Finder and choose **File → Put Back**.

Each window keeps its own search, selection, zoom, and editing session. All windows share the library, saved edits, and display preferences. If you edit the same photo in two windows, Focal asks before replacing changes saved in the other window.

For Live Photos, keep the JPEG or HEIC/HEIF still and its MOV in the same folder. Focal matches their embedded identifiers. Open both files together or choose **Browse This Folder…** to give Focal access to the pair. Editing, sharing, exporting, and moving a Live Photo to Trash apply to the still only. Open the MOV directly to work with the video.

Videos open paused. Slideshows show a still preview for the selected interval. Select only photos to use image editing, printing, and export.

For animations, **Copy Image**, **Print**, and **Export Current Frame…** use the frame on screen. Grid actions and batch exports use the first frame. Sharing or dragging an animation sends the original file. To rotate a frame, save it with **Edit Current Frame…** first.

Each export starts at original size. A long edge limit only reduces larger photos. For WebP, each side must be 16,383 pixels or less. Focal remembers JPEG and HEIC quality separately. Both metadata options start enabled and also apply to edited copies created by dragging or using **Open With**. Unedited files you drag out and photos you share can include camera details and GPS location. Focal shares edited photos as JPEG and uses PNG to preserve transparency.

### Library storage

The grid, timeline and filmstrip share previews. Cached previews remain available while a drive is disconnected and can age out as you browse other photos.

After Focal has been inactive for a minute, it can reclaim unused space in the library database. Cleanup runs when at least 32 MiB and 25% of the database are free. It waits for indexing to finish and skips active edits, exports and playback. **Clear Cache** only removes thumbnails.

## Build and test

Open `Focal.xcodeproj` and run the **Focal** scheme, or use these commands in a logged-in Mac desktop session. The universal Release build was verified with Xcode 27.3.

| Command | Result |
| --- | --- |
| `make app` | Build and verify `dist/Focal.app`. |
| `make dmg` | Create a drag-to-Applications installer and its SHA-256 file in `dist/`. |
| `make check` | Run the optimized Swift checks against temporary fixtures. |
| `make benchmark` | Measure 100,000-photo browsing and catalog storage before and after removing a test folder. |
| `make volume-check` | Check offline previews and reconnection with a temporary disk image. |
| `make ui-check` | Exercise the native interface in a separate test sandbox. Keep the desktop free. |
| `make visual-check` | Compare light and dark appearances against reviewed references on supported OS versions. |
| `make accessibility-check` | Check core control names and hit regions. Collect native accessibility observations. |
| `make performance-check` | Run three archive, grid and 48 MP image measurements. |
| `make stress-check` | Exercise repeated browsing, scrolling, resizing, editing and window closure. |
| `make release-check` | Run the full verification suite locally and collect the installer and `dist/release-report.md`. |

See the [release checklist](docs/RELEASE.md) for diagnostics, endurance testing, visual review, CI and manual verification. Licensing is a separate pre-publication decision.

## Benchmark

Measured on the same Mac before and after the release polish pass.

```text
Device    MacBook Air (Mac16,12)
Chip      Apple M4
CPU       10 cores (4 performance, 6 efficiency)
Memory    24 GB
macOS     27.3
Xcode     27.3
Commits   73c1142 → e7a3f38
Date      December 18, 2026
```

Each value is the median of three optimized runs. Reproduce the comparison with `make performance-check`. The [baseline](Tests/PerformanceBaseline.json) includes the original samples.

| Measurement | Before | After |
| --- | ---: | ---: |
| Index 100,000 JPEG paths | 5.436 s | 5.567 s |
| Read the first 128 cached records | 2.21 ms | 2.22 ms |
| Reconcile the archive in the background | 2.716 s | 2.772 s |
| First drawable thumbnail in a new window | 68 ms | 68 ms |
| Grid layout across 35 jumps, median | 5.82 ms | 1.95 ms |
| Grid layout across 35 jumps, p95 | 12.50 ms | 2.22 ms |
| Select All, main thread | 68.51 ms | 67.02 ms |
| Select All, including URL resolution | 187 ms | 187 ms |
| Decode a 48 MP JPEG thumbnail | 10 ms | 10 ms |
| Decode a 1,536 × 2,048 preview | 85 ms | 81 ms |
| Rotate, crop, adjust exposure and export a 4,000 × 3,000 JPEG | 48 ms | 48 ms |

The archive uses hard-linked JPEGs across 100 folders. The grid uses a seeded 100,000-row catalog with PNGs in sampled viewports. Grid timings exclude asynchronous thumbnail decoding. The image fixture is an EXIF-rotated 8,000 × 6,000 JPEG. Median peak resident memory was 133.5 MiB for indexing, 200.7 MiB for the grid suite and 426.8 MiB for the image suite, including fixture generation.

The initial scan, rescan and Select All remain above the 5 s, 2.5 s and 50 ms main-thread targets respectively.

Three launches of a separately signed Release copy with an empty library took 161.3 ms to finish launching and 307.1 ms to show a window at the median. Run `make launch-smoke` after `make app`. The test leaves your regular Focal library alone.

### Interactive stress test

A separate 59-second `make stress-check` run used 518 library items. Across 240 continuous scroll updates, main-thread work measured 0.98 ms median and 2.59 ms p95. The p95 interval between updates was 17.89 ms. The viewer settled in 27.30 ms at p95 after ten-step navigation bursts.

The run released 20 closed windows and their workspaces, returned from the viewer 100 times, toggled the sidebar 100 times and exercised 60 live adjustments on a 48 MP photo. Peak RSS was 469.7 MiB. RSS after five seconds idle was 447.3 MiB. The longer endurance test remains a separate release check.
