# Focal · Next iteration

The goal is to help someone review a folder, pick the photos they want to keep, and export a copy in the right size. Each feature works independently. Keep the current toolbar order, keyboard focus, and macOS 14 support. Use native controls and the existing sandbox permissions.

## 1. Favorites

**Interaction.** Select a library photo and press F, use the heart in the viewer, or choose Add to Favorites from a photo menu. A filled heart identifies a favorite in the grid and viewer. When the entire selection is already marked, offer Remove from Favorites. A mixed selection adds only the missing favorites. Never change a file or its Finder tags.

**Browsing.** Place Favorites under All Photos in the sidebar. Keep search, sort, Years, Months, grid selection, and arrow navigation scoped to the collection. Remember the collection on relaunch. Explain how to add the first favorite in the empty view. Removing the displayed favorite advances to the next result, falls back to the previous photo, then returns to the empty collection. Finder-only photos keep their temporary permissions. Indicate when a photo needs a library folder before it can be marked.

**Implementation and checks.** Store marks locally in SQLite and filter through the existing paged query. Follow unambiguous file identity through renames, Trash and Undo, and overlapping folders. Test replacement files, disconnected volumes, mixed selections, keyboard focus, and a large library. Keep bulk work off the main thread.

## 2. Viewer filmstrip

**Interaction.** Offer Show Filmstrip in View with ⌥⌘S. Start hidden and remember the choice. Show a compact horizontal row below the canvas when there is more than one photo. Hide it temporarily in Edit. Keep Info beside the canvas and strip. Use an accent outline and accessible selected state. A click jumps directly to the chosen photo. Arrow navigation keeps the current thumbnail visible without animating the main image.

**Implementation and checks.** Use the same source and order as viewer navigation, including searches, Favorites, selected sets, and Finder. Load only visible thumbnails and a small buffer. Reuse the image pipeline, honor saved edits, cancel obsolete work, and keep thumbnail loads out of Open Recent. Test rapid stepping, manual scrolling, resizing, first and last photos, return selection, and large collections.

## 3. Export quality and dimensions

**Interaction.** Keep the existing save panel, format picker, and metadata controls. Show JPEG quality with a live percentage and hide it for lossless PNG. Default to 94% and remember the last accepted quality. Offer original dimensions or a maximum long edge in pixels. Show the resulting width and height after orientation and cropping. Preserve aspect ratio, prevent upscaling, and block invalid input. Start each export at original dimensions to avoid accidental downsizing.

**Implementation and checks.** Read source dimensions asynchronously. Pass an immutable export configuration to the existing renderer. Resize after applying saved edits, before encoding. Update pixel metadata to match the copy. Verify portrait, landscape, rotated crops, small images, PNG transparency, metadata switches, cancellation, and unchanged original files. Keep clipboard and sharing at their existing resolution and quality.

## 4. Thumbnail filenames

**Interaction.** A checked Show Filenames command in View controls captions across the photo grid. Start visible. Hiding names removes the caption space too. Keep the same photos in view while preserving selection and keyboard focus. Leave date headings and the viewer title unchanged.

**Implementation and checks.** Persist the preference. Give the AppKit layout and reusable cells the same caption height. Keep filenames available to VoiceOver and in tooltips. Test toggling deep in the grid, at the bottom, after resizing, and after relaunch. Check heart placement with both layouts.

## 5. Viewer background

**Interaction.** Offer System, Black, Gray, and White in a checked Viewer Background submenu in View. Start with System. Apply changes immediately to the canvas and remember them. Leave the toolbar, sidebar, editor, and grid in their native appearance.

**Implementation and checks.** Use semantic colors for System and fixed neutral tones for the other choices. Keep loading and error messages legible. Verify transparent PNGs, light and dark appearances, full screen, zoom, pan, returning from Edit, and relaunch. Changing the backdrop must never alter image data or exported files.

## Integration and release

Implement the catalog, filmstrip, and export pipeline in parallel. Coordinate changes to shared menus, viewer state, and grid layout. Keep each feature independently reviewable with regression tests. Run `make check`, `make app`, `make benchmark`, and `make volume-check`. Exercise the signed build with isolated photos, including a narrow window and keyboard-only navigation. Check the original files against their initial checksums.
