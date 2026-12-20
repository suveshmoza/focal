<p align="center">
  <img src="Focal/Assets.xcassets/FocalMark.imageset/focal.svg" width="128" height="128" alt="Focal logo">
</p>

<h1 align="center">Focal</h1>

<p align="center">A native photo viewer and editor for macOS 14 and later.</p>

![Focal’s photo library, folder viewer, color adjustments, timeline, and crop tools](docs/images/focal-preview.jpg)

Browse photos where you keep them. Focal remembers your folders and saves edits separately from the originals.

## Install

Focal supports Intel and Apple silicon Macs. Download the disk image and its `.sha256` file from the same trusted release. For Focal 1.0, run this command in the download folder.

```sh
shasum -a 256 -c Focal-1.0-macOS.dmg.sha256
```

If verification fails, stop. Otherwise, open the disk image and drag **Focal** to **Applications**.

Focal is signed locally and hasn’t been notarized by Apple. If macOS blocks the first launch, confirm you trust the source before following [Apple’s instructions](https://support.apple.com/en-us/102445).

## Get started

- **Add a folder** by dragging it into Focal or clicking **Choose Folders…**. Focal includes subfolders. Removing a folder from the library leaves its files in place.
- **Open individual files** without adding their folders to the library. Press ⌘O or choose **Open With → Focal** in Finder.
- **Find photos** by filename (⌘F) or metadata (⇧⌘F). Browse by year or month, mark favorites with F, or select photos and press ⌘N to create an album.
- **Browse** by double-clicking a thumbnail and using the arrow keys. To browse only selected photos, press Return. Press Tab to hide or show the controls.
- **Edit** with ⌘E to adjust light and color, or ⌘K to crop and straighten. Hold M to compare with the original. Click **Done** to save.
- **Export** one or more photos with ⇧⌘E. Choose JPEG, HEIC, PNG, TIFF, or lossless WebP. Camera details and GPS location are included by default. You can turn them off in the export options.

Focal also opens Live Photos, animated GIF and WebP images, camera RAW files, and MOV, MP4, and M4V videos. RAW and video support depends on your Mac. For Live Photos, editing, exporting, and moving to Trash affect only the still image.

## Build and test

Install Xcode and its command-line tools. No developer account is required.

```sh
git clone https://github.com/suveshmoza/focal.git
cd focal
make app
open dist/Focal.app
```

Run `make check` in a logged-in macOS desktop session. See the [release checklist](docs/RELEASE.md) for packaging and additional tests, and the [performance baseline](Tests/PerformanceBaseline.json) for benchmark results.
