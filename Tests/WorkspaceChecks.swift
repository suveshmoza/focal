import AppKit
import Foundation
import SwiftUI

@MainActor
private final class TestHistory: RecentPhotoHistory {
    var maximumRecentDocumentCount = 3
    var recentDocumentURLs = [URL]()
    var visits = [URL]()

    func noteNewRecentDocumentURL(_ url: URL) {
        visits.append(url)
        recentDocumentURLs.removeAll { $0 == url }
        recentDocumentURLs.insert(url, at: 0)
    }

    func clearRecentDocuments(_ sender: Any?) { recentDocumentURLs.removeAll() }
}

/// Exercises document and library navigation without showing a window or selecting a real folder.
@main
@MainActor
struct WorkspaceChecks {
    private static func require(_ condition: Bool, _ detail: String) throws {
        if !condition { throw CatalogError(message: detail) }
    }

    private static func eventually(_ detail: String, _ predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !predicate() {
            try require(ProcessInfo.processInfo.systemUptime < deadline, detail)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func checkRecentPhotos(in base: URL, readable: URL) throws {
        let history = TestHistory()
        let recents = RecentPhotos(controller: history)
        let first = base.appendingPathComponent("West/Trip/Lake.png", isDirectory: false)
        let second = base.appendingPathComponent("East/Trip/Lake.png", isDirectory: false)
        let remote = URL(string: "https://example.invalid/Lake.png")!
        history.maximumRecentDocumentCount = 8
        history.recentDocumentURLs = [remote, base.appendingPathComponent("notes.txt"), first, first,
                                      second, readable] + (1...4).map { base.appendingPathComponent("\($0).jpg") }
        let entries = recents.entries(limit: 5)
        try require(entries.count == 5 && entries.prefix(3).map(\.url) == [first, second, readable],
                    "Recent photos must filter unsupported URLs and duplicates before applying the limit")
        try require(entries.prefix(2).map(\.title) == ["Lake.png — West/Trip", "Lake.png — East/Trip"],
                    "Use only enough of the parent folder to distinguish duplicate filenames")
        try require(recents.entries(limit: 1).first?.title == "Lake.png", "A unique visible name needs no suffix")
        history.maximumRecentDocumentCount = 2
        try require(recents.entries(limit: 5).count == 2, "Use the smaller macOS recent item limit")
        history.maximumRecentDocumentCount = 0
        try require(recents.entries(limit: 5).isEmpty, "Disabled history hides previously viewed photos")

        var opened = [URL]()
        var presentations = 0
        for url in [remote, readable, first] {
            RecentPhotos.reopen(url, present: {
                presentations += 1
                return nil
            }, open: { opened.append($0) })
        }
        try require(opened == [readable] && presentations == 1,
                    "Only missing local photos need a recovery window")
    }

    private static func checkAdjustmentSidebar(_ model: Workspace) async throws {
        let root = NSHostingView(rootView: PhotoEditor(model: model, preview: nil).frame(width: 272))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 272, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.orderBack(nil)
        defer { window.close() }
        func controls(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl { return [control] }
            return view.subviews.flatMap(controls)
        }
        func showsAllAdjustments() -> Bool {
            root.layoutSubtreeIfNeeded()
            let items = controls(in: root)
            return !items.contains { $0 is NSSegmentedControl }
                && items.filter { ($0 as? NSTextField)?.isEditable == true }.count == 7
        }
        try await eventually("Expected all seven adjustments in one sidebar", showsAllAdjustments)
        let original = model.edit
        model.beginCrop()
        try await eventually("Show crop controls") { controls(in: root).contains { $0 is NSStepper } }
        model.finishCrop(apply: false)
        try await eventually("Restore all adjustments after cropping", showsAllAdjustments)
        try require(model.edit == original && !model.canUndo, "Discarding an unchanged crop must preserve edits")
    }

    private static func checkExportAccessory(_ preferences: UserDefaults) throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Test.jpg"
        func select(_ popup: NSPopUpButton, _ index: Int) {
            popup.selectItem(at: index)
            popup.sendAction(popup.action, to: popup.target)
        }
        let first = ExportAccessory(panel: panel, preferences: preferences)
        let controls = [first.camera, first.location]
        try require(controls.map(\.title) == ["Include camera details", "Include location information"]
                    && controls.allSatisfy { $0.state == .on }, "Export metadata should default to included")
        first.showDimensions(CGSize(width: 1200, height: 1800))
        try require(first.dimensions.stringValue == "1200 × 1800 pixels" && first.longEdge.isHidden
                    && first.quality.integerValue == 94, "Export should start at full dimensions with 94% JPEG quality")
        first.camera.state = .off
        first.quality.doubleValue = 73.2
        first.quality.sendAction(first.quality.action, to: first)
        try require(first.quality.accessibilityValueDescription() == "73%", "Quality percentage should update live")
        select(first.sizePicker, 1)
        try require(!first.longEdge.isHidden && first.dimensions.stringValue == "1200 × 1800 pixels",
                    "A large maximum should not upscale")
        for invalid in ["", "0", "-8", "12.3", "100px", String(repeating: "9", count: 30)] {
            first.longEdge.stringValue = invalid
            first.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            try require(first.acceptOptions() == nil && preferences.object(forKey: "exportJPEGQuality") == nil,
                        "Invalid sizes must never commit preferences")
            do {
                try first.panel(panel, validate: URL(fileURLWithPath: "/tmp/Test.jpg"))
                throw CatalogError(message: "Save panel accepted an invalid size")
            } catch ImagePipeline.Failure.invalidLongEdge {}
        }
        first.longEdge.stringValue = "800"
        first.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        try require(first.dimensions.stringValue == "533 × 800 pixels", "Expected a rounded live size preview")
        let saved = first.acceptOptions()
        try require(saved == ExportOptions(includeCameraDetails: false, quality: 73, maxLongEdge: 800),
                    "Export did not capture the panel choices")

        let cancelled = ExportAccessory(panel: panel, preferences: preferences)
        cancelled.camera.state = .on
        cancelled.location.state = .off
        cancelled.quality.integerValue = 20
        let next = ExportAccessory(panel: panel, preferences: preferences)
        try require(next.acceptOptions() == ExportOptions(includeCameraDetails: false, quality: 73),
                    "Keep accepted quality and metadata, resetting only the size")
        select(next.sizePicker, 1)
        next.longEdge.stringValue = ""
        select(next.sizePicker, 0)
        next.quality.integerValue = 25
        next.location.state = .off
        select(next.format, 1)
        try require(next.view.row(at: 1).isHidden && panel.nameFieldStringValue == "Test.png",
                    "PNG should hide JPEG controls and update the extension")
        try require(next.acceptOptions()?.includeLocation == false, "PNG should ignore a hidden size field")
        select(next.format, 0)
        try require(!next.view.row(at: 1).isHidden && panel.nameFieldStringValue == "Test.jpg", "JPEG controls missing")
        let final = ExportAccessory(panel: panel, preferences: preferences)
        try require(final.acceptOptions() == ExportOptions(includeCameraDetails: false, includeLocation: false, quality: 73),
                    "PNG should remember metadata choices without replacing JPEG quality")
        try require(final.format.itemTitles == ["JPEG", "PNG", "HEIC", "TIFF", "WebP"], "Missing export formats")
        panel.nameFieldStringValue = "Trip.2026.jpg"
        for (index, type) in ExportFormat.allCases.enumerated() {
            select(final.format, index)
            try require(final.selectedFormat == type && panel.allowedContentTypes == [type.type]
                        && panel.nameFieldStringValue == "Trip.2026." + type.rawValue, "Incorrect extension for " + type.title)
            try require(final.view.row(at: 1).isHidden == (type != .jpeg && type != .heic), "Unexpected quality control")
        }
        final.showDimensions(CGSize(width: 16_383, height: 500))
        try require(final.acceptOptions() != nil, "WebP should support 16,383 pixels")
        final.showDimensions(CGSize(width: 16_384, height: 500))
        try require(final.acceptOptions() == nil, "WebP must flag unsupported dimensions before saving")
        select(final.sizePicker, 1)
        try require(final.acceptOptions()?.maxLongEdge == 2048, "A smaller WebP export should be allowed")
        select(final.format, 2)
        final.quality.integerValue = 66
        select(final.format, 0)
        try require(final.quality.integerValue == 73, "Switching format lost JPEG quality")
        select(final.format, 2)
        try require(final.acceptOptions()?.quality == 66, "Switching format lost HEIC quality")
        let restored = ExportAccessory(panel: panel, preferences: preferences)
        select(restored.format, 2)
        try require(restored.quality.integerValue == 66 && preferences.integer(forKey: ExportPreferenceKey.quality) == 73,
                    "HEIC quality must persist independently")
    }

    private static func checkImmersive(_ library: PhotoLibrary, photos: [URL]) throws {
        let name = "Focal-Immersive-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let model = Workspace(library: library, preferences: preferences)
        model.toggleImmersive()
        try require(!model.isImmersive, "Tab must stay available for library keyboard focus")
        model.openExternal(photos)
        model.showsFilmstrip = true
        model.toggleInfo()
        model.zoom = .actual
        model.toggleImmersive()
        try require(!model.infoVisible && !model.filmstripVisible && model.zoom == .actual,
                    "Immersive viewing should hide controls without changing zoom")
        try require(preferences.bool(forKey: "showsFilmstrip"), "Hiding the filmstrip must preserve its preference")
        model.step(1)
        try require(model.isImmersive && model.photo == photos[1], "Navigation must stay immersive")
        model.toggleImmersive()
        try require(model.infoVisible && model.filmstripVisible, "Tab should restore both panels")
        model.toggleImmersive()
        model.toggleInfo()
        try require(!model.isImmersive && model.infoVisible, "Show Info should reveal a hidden inspector")
        model.toggleImmersive()
        model.toggleFilmstrip()
        try require(!model.isImmersive && model.filmstripVisible, "Show Filmstrip should reveal a hidden strip")
        model.toggleImmersive()
        model.beginEditing()
        model.toggleImmersive()
        try require(!model.isImmersive && model.isEditing, "The editor must keep its controls and Tab focus")
        model.cancelEditing()
        model.toggleImmersive()
        model.openExternal(photos[0])
        try require(!model.isImmersive && model.folderPromptVisible, "New Finder sessions need the folder prompt")
        model.toggleImmersive()
        try require(!model.folderPromptVisible && model.needsFolderAccess, "Hide the prompt without granting access")
        model.backToLibrary()
        try require(!model.isImmersive && model.photo == nil, "Returning to the library should restore the toolbar")
        print("Immersive viewing, navigation and layout restoration passed.")
    }

    private static func checkHistogram() async throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmap = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                               space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.clear(CGRect(x: 0, y: 0, width: 2, height: 1))
        let empty = await HistogramSample.measure(bitmap.makeImage()!)
        try require(empty == nil, "A transparent image should have no histogram")
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        bitmap.setFillColor(red: 0, green: 1, blue: 0, alpha: 0.5)
        bitmap.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        guard let sample = await HistogramSample.measure(bitmap.makeImage()!) else {
            throw CatalogError(message: "Missing histogram")
        }
        try require(sample.brightness == 38, "Average brightness must weight colors by opacity")
        let red = sample.channels[0], green = sample.channels[1]
        try require(red[127] > 0.8 && green[127] > 0.55 && green[127] < 0.6,
                    "Unpremultiply colors before binning and weight the bins by opacity")
        try require(red[1..<127].allSatisfy { $0 == 0 }, "Histogram sampling interpolated the red-green edge")

        let stripes = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        stripes.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        stripes.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
        stripes.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        for x in stride(from: 0, to: 480, by: 3) {
            stripes.fill(CGRect(x: x, y: 0, width: 1, height: 320))
        }
        let reduced = await HistogramSample.measure(stripes.makeImage()!)
        try require(reduced?.channels[0][1..<127].allSatisfy { $0 == 0 } == true,
                    "Downsampling black and white stripes introduced midtones")
    }

    static func main() async throws {
        _ = NSApplication.shared
        try await checkHistogram()
        let fm = FileManager.default
        let name = "Focal-WorkspaceChecks-" + UUID().uuidString
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(name)
        let root = base.appendingPathComponent("Photos")
        let nested = root.appendingPathComponent("Nested")
        let other = base.appendingPathComponent("Other")
        let db = base.appendingPathComponent("Library.sqlite")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: other, withIntermediateDirectories: true)

        // Every file is a real image so the viewer's neighbor prefetch uses its production path.
        let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
        func image(_ folder: URL, _ filename: String, _ modified: TimeInterval) throws -> URL {
            let file = folder.appendingPathComponent(filename)
            try pixels.write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: file.path)
            return file.resolvingSymlinksInPath().standardizedFileURL
        }
        let two = try image(root, "Photo 2.png", 100)
        let ten = try image(root, "Photo 10.png", 300)
        _ = try image(root, "Photo 32.png", 200)
        let nestedPhoto = try image(nested, "Nested.png", 400)
        _ = try image(root, ".hidden.png", 600)
        let outside = try image(base, "Outside.png", 500)
        let otherPhoto = try image(other, "Other.png", 350)
        try Data().write(to: root.appendingPathComponent("notes.txt"))
        let alias = URL(fileURLWithPath: "/private/tmp/" + name + "/Photos/Photo 2.png")

        let library = PhotoLibrary(databaseURL: db, watchChanges: false)
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }
        let work = Workspace(library: library, preferences: prefs)
        let history = TestHistory()
        work.recents = RecentPhotos(model: work, controller: history)
        try checkRecentPhotos(in: base, readable: two)
        try checkExportAccessory(prefs)
        try checkImmersive(library, photos: [two, ten])
        try await checkSlideshow()
        try await checkFilters()
        try await checkStraighten()
        try await checkWindowSync()
        try await checkSettings()

        // AppKit copies menu items when opening the toolbar overflow.
        let zoom = PhotoZoomItem(model: work, window: nil)
        for item in [ThumbnailSizeItem(model: work, window: nil), zoom] {
            guard let overflow = item.menuFormRepresentation, overflow.view == nil,
                  let copy = overflow.copy() as? NSMenuItem, let action = copy.action else {
                throw CatalogError(message: "Toolbar sliders need copyable overflow commands.")
            }
            try require(copy.target === item && item.responds(to: action), "Overflow lost its slider action")
        }
        let title = PhotoTitleItem(itemIdentifier: .init("photoTitle"))
        try require(!title.isBordered, "The viewer should display a plain photo title")
        let longName = String(repeating: "Long filename ", count: 10) + ".jpg"
        title.update(filename: longName, count: "50,001 of 100,000")
        guard let stack = title.view as? NSStackView, let count = stack.arrangedSubviews.last as? NSTextField else {
            throw CatalogError(message: "Missing photo title or count")
        }
        ViewerToolbar.resize([zoom, title], windowWidth: 660)
        let compactWidth = stack.fittingSize.width
        try require(compactWidth <= 112 && title.toolTip == longName, "Compact titles must preserve the full name on hover")
        try require(count.alignment == .center && count.stringValue == "50,001 of 100,000", "Centered photo count")
        ViewerToolbar.resize([zoom, title], windowWidth: 1200)
        try require(stack.fittingSize.width > compactWidth, "A long title should expand when space allows")
        title.update(filename: "Outside.png", count: "")
        try require(count.isHidden && title.toolTip == "Outside.png", "Single photos should clear the previous count")
        title.update(filename: "Photo 10.png", count: "2 of 3")
        try require(!count.isHidden && count.stringValue == "2 of 3", "Browsing should restore the count")
        let screen = NSRect(x: -1440, y: 0, width: 1440, height: 900)
        let slider = NSRect(x: -1200, y: 650, width: 90, height: 24)
        let tipSize = NSSize(width: 50, height: 24)
        let tip = ZoomTip.placement(size: tipSize, slider: slider, screen: screen)
        try require(tip.midX == slider.midX && tip.minY > slider.maxY, "Zoom feedback belongs above the slider")
        let atTop = slider.offsetBy(dx: 0, dy: screen.maxY - slider.maxY)
        let below = ZoomTip.placement(size: tipSize, slider: atTop, screen: screen)
        try require(screen.contains(below) && below.maxY < atTop.minY, "Keep zoom feedback visible at the screen edge")
        let nearLeft = slider.offsetBy(dx: screen.minX - slider.midX, dy: 0)
        try require(screen.contains(ZoomTip.placement(size: tipSize, slider: nearLeft, screen: screen)),
                    "Zoom feedback must stay on the current display")
        try require(ZoomSliderPosition(zoom: .fit, fit: nil, holding: nil) == nil,
                    "Opening must wait for a real fit before drawing the thumb")
        let manual = ZoomSliderPosition(zoom: .scale(2), fit: 0.025, holding: nil)
        let pending = ZoomSliderPosition(zoom: .fit, fit: nil, holding: manual)
        try require(pending?.scale == 2 && pending?.limits.lowerBound == 0.025,
                    "Switching photos must preserve the previous thumb and range during loading")
        let next = ZoomSliderPosition(zoom: .fit, fit: 12, holding: pending)
        try require(next?.scale == 12 && next?.limits.upperBound == 12,
                    "The next image should supply its own fit and zoom range")
        try require(ZoomSliderPosition(zoom: .fit, fit: nil, holding: next) == next,
                    "Closing the viewer must not reset the thumb")
        work.toggleInfo()
        try require(!work.isShowingInfo, "Info requires a photo")

        work.openExternal(outside)
        try require(work.photo?.lastPathComponent == "Outside.png" && work.needsFolderAccess &&
                    work.total == 1 && library.folders.isEmpty, "External open should precede onboarding.")
        work.step(1)
        try require(!work.canNext && !work.canPrevious && work.position == 0, "Single-file bounds")

        work.backToLibrary()
        let package = base.appendingPathComponent("Sample.app")
        try fm.createDirectory(at: package, withIntermediateDirectories: false)
        for invalid in [[root, outside], [root, package], [root, base.appendingPathComponent("Missing")],
                        [two, root.appendingPathComponent("notes.txt")], [root.appendingPathComponent("notes.txt")]] {
            try require(!work.handleDrop(invalid) && library.statusMessage != nil &&
                        library.folders.isEmpty && work.photo == nil, "Invalid drops must leave onboarding intact")
            library.statusMessage = nil
        }
        try require(work.handleDrop([ten, two, alias, otherPhoto]) && work.total == 3 &&
                    work.photo == otherPhoto && !work.needsFolderAccess && library.folders.isEmpty,
                    "Multi-file onboarding must stay outside the library and deduplicate aliases")
        work.didDisplay(otherPhoto)
        work.didDisplay(otherPhoto)
        work.step(1)
        work.didDisplay(otherPhoto)
        work.didDisplay(two)
        try require(work.photo == two, "Finder selections use natural filename order")
        work.step(1)
        try require(work.photo == ten && !work.canNext, "Finder selections stop at the last supplied photo")
        try require(history.visits == [otherPhoto, two], "Only successfully displayed photos enter Open Recent")
        history.maximumRecentDocumentCount = 0
        work.didDisplay(ten)
        try require(history.visits.count == 2, "Respect disabled recent items")
        history.maximumRecentDocumentCount = 3
        let menu = work.recents.menu { [weak work] in work }
        try require(menu.items.first?.title == two.lastPathComponent, "Recents list should show the latest photo first")
        menu.performActionForItem(at: 0)
        try require(work.photo == two && work.total == 1 && work.needsFolderAccess, "Open Recent uses normal viewing")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Clear Menu"))
        try require(history.recentDocumentURLs.isEmpty && work.recents.entries(limit: 5).isEmpty,
                    "Clear Menu must empty both recent photo lists")
        work.backToLibrary()
        let target = outside.resolvingSymlinksInPath().standardizedFileURL
        try require(work.handleDrop([outside]) && work.photo == target && work.needsFolderAccess &&
                    library.folders.isEmpty, "Dropping a photo must not enroll its folder")
        try require(!work.handleDrop([root]) && library.folders.isEmpty && work.photo == target,
                    "A viewer drop must not grant library access")
        library.statusMessage = nil
        work.backToLibrary()
        try require(work.libraryCount == 0, "New library should start empty")
        try require(work.handleDrop([root, other]) && library.folders.count == 2 && work.photo == nil,
                    "A folder drop should open the library")
        try await eventually("Library indexing timed out.") { !library.isIndexing }
        try require(library.statusMessage == nil, library.statusMessage ?? "Bookmark creation failed.")
        try require(library.count(in: nil) == 5, "Expected five indexed photos.")
        try require(work.librarySubtitle == "5 items", "The library subtitle must update after indexing")
        try require(!work.handleDrop([nested]) && library.folders.count == 2, "Only onboarding accepts folders")
        library.statusMessage = nil
        try require(work.handleDrop([two, ten]) && work.photo == two && work.total == 2,
                    "Multi-file drops should exclude authorized siblings")
        guard let rootID = library.folders.first(where: { $0.url.lastPathComponent == "Photos" })?.id else {
            throw CatalogError(message: "Missing root.")
        }

        for path in [two, alias] {
            work.openExternal(path)
            try await eventually("Finder siblings missing for " + path.path) { work.total == 3 }
            try require(!work.needsFolderAccess && work.position == 0, "A library ancestor supplies folder access.")
            work.step(-1)
            try require(work.position == 0 && !work.canPrevious, "Previous at start")
            work.step(1)
            try require(work.photo?.lastPathComponent == ten.lastPathComponent && work.position == 1, "Natural filename order")
            for _ in 0..<12 { work.step(1) }
            try require(work.photo?.lastPathComponent == "Photo 32.png" && work.position == 2 && !work.canNext, "Next at end")
            for _ in 0..<12 { work.step(-1) }
            try require(work.photo?.lastPathComponent == two.lastPathComponent, "Rapid previous navigation")
        }

        // Interrupt an in-flight folder listing by opening a different, unapproved file.
        work.openExternal(two)
        work.openExternal(outside)
        try await Task.sleep(nanoseconds: 120_000_000)
        try require(work.photo?.lastPathComponent == "Outside.png" && work.needsFolderAccess &&
                    work.total == 1 && work.position == 0, "Stale listing replaced the new viewer context.")

        guard let otherID = library.folders.first(where: { $0.url.lastPathComponent == "Other" })?.id else {
            throw CatalogError(message: "Missing second folder.")
        }
        work.chooseLibraryFolder(otherID)
        try require(work.libraryTitle == "Other" && work.librarySubtitle == "1 item", "Singular folder count")
        work.chooseLibraryFolder(rootID)
        try require(work.librarySubtitle == "4 items", "Folder subtitle must include nested photos")
        try require(work.libraryView == .allPhotos, "Library opens with the full grid")
        work.backToLibrary()
        try require(work.sort == .dateTaken && !work.ascending, "Default to newest capture first")
        work.setSort(.filename)
        try require(work.ascending, "Filename sort starts at A")
        let controls = LibraryControls(model: work)
        let search = controls.searchItem(.init("search"))
        let sort = controls.sortMenu()
        try require(sort.item(withTitle: "Filename")?.state == .on &&
                    sort.item(withTitle: "A to Z")?.state == .on, "Sort menu checkmarks")
        work.search("Nested")
        work.search("unmatched")
        work.search("PhOtO ")
        try await eventually("Debounce did not show the latest query") { work.searchText == "PhOtO" }
        controls.refresh()
        try require(search.searchField.stringValue == "PhOtO " && work.libraryCount == 3, "Filename search")
        work.openFromGrid(two)
        work.step(1)
        try require(work.photo == ten && work.position == 1 && work.total == 3, "Follow the filtered grid")
        work.backToLibrary()
        work.search("NESTED", immediately: true)
        try require(work.libraryCount == 1 && work.selection == nil, "Descendant search resets selection")
        work.search("Other", immediately: true)
        try require(work.libraryCount == 0, "Folder search must exclude other folders")
        work.chooseLibraryFolder(nil)
        try require(work.libraryCount == 1, "All Photos should expand the search scope")
        work.search("")
        work.chooseLibraryFolder(rootID)
        work.setSort(.fileSize, ascending: true)
        work.cellSize = 212
        work.showLibrarySidebar = false
        try require(work.showsFilenames && !work.showsFilmstrip && work.viewerBackground == .system,
                    "The default appearance must match the existing grid and viewer")
        work.showsFilenames = false
        work.showsFilmstrip = true
        work.viewerBackground = .black
        let restored = Workspace(library: library, preferences: prefs)
        try require(!restored.showsFilenames && restored.showsFilmstrip && restored.viewerBackground == .black,
                    "Remember grid captions, filmstrip and viewer background")
        try require(restored.sort == .fileSize && restored.ascending, "Keep sort direction across launches")
        try require(restored.folder == rootID && restored.cellSize == 212 && !restored.showLibrarySidebar,
                    "Restore the sidebar folder, visibility and thumbnail size")
        work.setSort(.dateTaken)
        let subset = PhotoSelection(urls: [nestedPhoto, two], primary: nestedPhoto)
        work.selectedPhotos = subset
        try require(work.librarySubtitle.contains("2 selected"), "Selection count in subtitle")
        try require(work.libraryCounts == LibrarySubtitle(total: 4, unit: "items", selected: 2, suffix: ""),
                    "The animated subtitle must use the same scope and selection")
        for boundary in [10, 1_000, 100_000] {
            let before = LibraryTitleItem.countPlaceholder(boundary - 1, limit: 100_000)
            let after = LibraryTitleItem.countPlaceholder(boundary, limit: 100_000)
            try require(before == after && before >= boundary, "Count width changed at \(boundary)")
        }
        try require(LibraryTitleItem.countPlaceholder(1, limit: 100_000) == 10 &&
                    LibraryTitleItem.countPlaceholder(1, limit: 4) == 4,
                    "Small selections should reserve at most one extra digit")
        work.openFromGrid(nestedPhoto)
        work.step(1)
        try require(work.photo == two && work.total == 2 && !work.canNext, "Selection-only navigation")
        work.backToLibrary()
        try require(work.selectedPhotos == subset, "Returning restores the whole selection")
        work.changeLibraryView(.years)
        try require(Workspace(library: library, preferences: prefs).libraryView == .years, "Restore Years")
        let years = try await library.periods(in: rootID, by: .year)
        try require(years.count == 1 && years[0].count == 4, "Year covers respect the selected folder")
        work.openPeriod(years[0])
        try require(work.libraryView == .months && work.yearToReveal == years[0].start, "Reveal the selected year")
        let timeline = Workspace(library: library, preferences: prefs)
        try require(timeline.libraryView == .months && timeline.yearToReveal == nil, "Remember Months after opening a year")
        let months = try await library.periods(in: rootID, by: .month)
        work.openPeriod(months[0])
        try require(work.libraryView == .allPhotos && work.selection == months[0].cover.url &&
                    work.folder == rootID && work.yearToReveal == nil, "Month jump keeps the active folder")
        work.openFromGrid(nestedPhoto)
        try require(work.total == 4 && work.position == 0, "Filtered grid includes its subdirectories.")
        work.toggleInfo()
        work.updateFitScale(for: nestedPhoto, scale: 0.4)
        try require(work.zoomLabel == "Fit", "Fit mode should identify itself on the zoom slider")
        work.stepZoom(increasing: true)
        try require(work.zoom == .scale(0.5), "Zoom In should start at the displayed fit scale")
        try require(work.zoomLabel == 0.5.formatted(.percent), "Manual zoom should display its percentage")
        work.stepZoom(increasing: false)
        try require(work.zoom == .fit && work.zoomLabel == "Fit", "Zoom Out should stop at fit")
        work.updateFitScale(for: nestedPhoto, scale: 1)
        try require(work.zoomLabel == "Fit", "Resizing to 100% should preserve the Fit label")
        work.zoom = .actual
        try require(work.zoomLabel == 1.0.formatted(.percent), "Actual Size should still display 100%")
        work.step(1)
        try require(work.zoomLabel == nil, "Hide the tooltip until the next photo is ready")
        work.updateFitScale(for: nestedPhoto, scale: 0.6)
        try require(work.isShowingInfo && work.zoom == .fitOrActual && work.fitScale == nil,
                    "Navigation should retain Info and discard the previous photo's zoom")
        work.updateFitScale(for: ten, scale: 3)
        try require(work.zoomLabel == 1.0.formatted(.percent) &&
                    ZoomSliderPosition(zoom: work.zoom, fit: work.fitScale, holding: nil)?.scale == 1,
                    "Small photos should open at 100% on the zoom slider")
        work.stepZoom(increasing: true)
        try require(work.zoom == .scale(1.25), "Zoom In should start at actual size for small photos")
        work.viewing.enlargeSmallPhotos = true
        try require(work.zoom == .scale(1.25), "Changing the opening preference should preserve manual zoom")
        try require(work.photo?.lastPathComponent == ten.lastPathComponent && work.selection == work.photo, "Folder grid order and selection")
        work.backToLibrary()
        try require(!work.isShowingInfo, "Closing the viewer should dismiss Info")
        try require(work.photo == nil && work.folder == rootID && work.selection?.lastPathComponent == ten.lastPathComponent, "Return to library selection")

        work.chooseLibraryFolder(nil)
        try require(work.libraryTitle == "All Photos" && work.librarySubtitle == "5 items", "Restore library count")
        work.openFromGrid(nestedPhoto)
        work.updateFitScale(for: nestedPhoto, scale: 3)
        try require(work.zoom == .fit && work.zoomLabel == "Fit" && work.zoom.scale(fit: 3) == 3,
                    "Enlarge small photos should restore full fit on opening")
        work.viewing.enlargeSmallPhotos = false
        work.step(1)
        try require(work.photo?.lastPathComponent == otherPhoto.lastPathComponent && work.total == 5, "All Photos crosses library folders.")
        work.openExternal(alias)
        try require(work.zoom == .fitOrActual, "Finder should use the same opening zoom as the grid")
        try await eventually("Alias siblings did not load before editing.") { work.total == 3 }
        work.beginEditing()
        work.toggleInfo()
        try require(!work.isShowingInfo, "Info should not cover the editing inspector")
        try await checkAdjustmentSidebar(work)
        var recipe = work.edit
        recipe.exposure = 0.25
        work.updateEdit(recipe, continuous: true)
        recipe.exposure = 0.50
        work.updateEdit(recipe, continuous: true)
        work.endAdjustment()
        var secondDrag = recipe
        secondDrag.exposure = 0.75
        work.updateEdit(secondDrag, continuous: true)
        work.endAdjustment()
        work.undo()
        try require(work.edit == recipe, "Consecutive slider drags should undo separately")
        recipe.geometry.append(.rotateRight)
        work.updateEdit(recipe)
        work.undo()
        try require(work.edit.geometry.isEmpty && work.edit.exposure == 0.5, "Undo rotation")
        work.undo()
        try require(work.edit == PhotoEdit() && !work.canUndo, "Continuous slider undo")
        work.redo()
        work.redo()
        try require(work.edit == recipe && !work.canRedo, "Redo restores all edits")
        let beforeToneAdjustments = recipe
        recipe.highlights = -0.25
        recipe.shadows = 0.35
        recipe.warmth = 0.2
        recipe.tint = -0.1
        work.updateEdit(recipe, continuous: true)
        recipe.tint = 0.45
        work.updateEdit(recipe, continuous: true)
        work.endAdjustment()
        work.undo()
        try require(work.edit == beforeToneAdjustments, "Undo tone adjustments without losing earlier edits")
        work.redo()
        try require(work.previewEdit == recipe, "Restore white balance and tone in the live preview")
        work.step(1)
        try require(work.photo?.lastPathComponent == two.lastPathComponent, "Navigation during editing")
        work.compare(true)
        try require(work.showingOriginal && work.previewEdit == PhotoEdit() && work.pendingEdit == recipe,
                    "Comparison must leave the active edit intact")
        work.compare(false)
        let size = CGSize(width: 1600, height: 1200)
        work.beginCrop()
        var crop = work.crop!
        let presetRevision = work.cropPresetRevision
        crop.choose(.square, source: size)
        work.updateCrop(crop, animateFrame: true)
        try require(work.pendingEdit.outputSize(for: size) == CGSize(width: 1200, height: 1200),
                    "A square preset must use upright pixels")
        let square = crop
        crop.choose(.portrait, source: size, portrait: false)
        work.updateCrop(crop, animateFrame: true)
        let landscape = crop
        crop.choose(.portrait, source: size, portrait: true)
        work.updateCrop(crop, animateFrame: true)
        try require(work.pendingEdit.outputSize(for: size) == CGSize(width: 1200, height: 1500),
                    "Swapping orientation should commit the final frame immediately")
        let portrait = crop
        crop.resetFrame()
        work.updateCrop(crop, animateFrame: true)
        for expected in [portrait, landscape, square] {
            work.undo()
            try require(work.crop == expected, "Each preset change should make exactly one Undo step")
        }
        crop = square
        crop.transform(.rotateLeft)
        work.updateCrop(crop)
        try require(work.cropPresetRevision == presetRevision + 4, "Undo and transforms must not trigger preset motion")
        try require(work.previewEdit.geometry.count == 2 && work.pendingEdit.geometry.count == 3,
                    "Transform should keep the full frame under the crop overlay")
        work.undo()
        try require(work.crop == square, "Undo inside Crop")
        work.redo()
        try require(work.crop == crop, "Redo inside Crop")
        work.finishCrop(apply: false)
        try require(work.edit == recipe && work.canUndo, "Discard Crop should preserve prior adjustments and history")
        work.beginCrop()
        let selection = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        work.moveCrop(to: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        work.moveCrop(to: selection)
        work.endCropDrag()
        work.undo()
        try require(work.crop?.rect == CropDraft.full && !work.canUndo, "A crop drag should be one change")
        work.redo()
        work.finishCrop(apply: true)
        let trimmed = work.edit
        work.beginCrop()
        try require(work.crop?.rect == selection && work.previewEdit == recipe, "Reopening should reveal the untrimmed base")
        work.moveCrop(to: CropDraft.full)
        work.finishCrop(apply: true)
        try require(work.edit == recipe, "Extending the frame should restore the full image")
        work.undo()
        try require(work.edit == trimmed, "Undo applied crop")
        work.redo()
        try require(work.edit == recipe, "Redo applied crop")
        work.beginCrop()
        work.moveCrop(to: selection)
        recipe.crop(to: selection)
        try require(work.commit() && !work.isEditing && !work.isCropping && work.edit == recipe,
                    "Done should save the active crop")

        let reopenedLibrary = PhotoLibrary(databaseURL: db, watchChanges: false)
        let reopened = Workspace(library: reopenedLibrary, preferences: prefs)
        try require(reopened.folder == nil && reopened.libraryView == .allPhotos && reopened.photo == nil,
                    "Remember All Photos without reopening the viewer")
        reopened.openExternal(two)
        try require(reopened.edit == recipe, "Edited photo should restore across launch and equivalent /tmp paths.")
        reopened.beginEditing()
        var replacement = reopened.edit
        replacement.saturation = 1.5
        reopened.updateEdit(replacement)
        reopened.cancelEditing()
        try require(reopened.edit == recipe && !reopened.isEditing, "Cancel restores saved adjustments")
        reopened.revert()
        try require(reopened.edit == PhotoEdit() && library.savedEdit(for: alias) == PhotoEdit(), "Revert across aliases")
        try require(try Data(contentsOf: two) == pixels, "Source file changed.")
        try await eventually("Reopened library indexing timed out.") { !reopenedLibrary.isIndexing }
        // Simulate an unavailable drive with a missing fixture directory between launches.
        reopened.backToLibrary()
        reopened.chooseLibraryFolder(otherID)
        reopened.changeLibraryView(.years)
        LibraryControls(model: reopened).beginSearch()
        reopened.search("Other", immediately: true)
        try require(reopened.libraryView == .allPhotos, "Search uses the grid temporarily")
        reopened.openExternal(outside)
        reopened.beginEditing()
        reopened.updateEdit(replacement)
        try fm.removeItem(at: other)
        let offline = PhotoLibrary(databaseURL: db, watchChanges: false)
        let resumed = Workspace(library: offline, preferences: UserDefaults(suiteName: name)!)
        try require(resumed.folder == otherID && resumed.selectedFolder?.isAvailable == false &&
                    resumed.libraryCount == 1 && resumed.libraryView == .years, "Restore a disconnected folder from cache")
        try require(resumed.searchInput.isEmpty && resumed.searchText.isEmpty && resumed.photo == nil &&
                    !resumed.isEditing && resumed.edit == PhotoEdit(), "Search, Viewer and draft edits stay transient")
        resumed.openExternal(outside)
        try require(resumed.photo == outside && resumed.needsFolderAccess, "Finder opens ahead of a restored timeline")
        resumed.backToLibrary()
        try require(resumed.libraryView == .years && resumed.folder == otherID, "Back reveals the restored folder")
        try await eventually("Offline library indexing timed out.") { !offline.isIndexing }
        resumed.changeLibraryView(.allPhotos)
        resumed.selection = otherPhoto
        let offlineActions = resumed.photoActions
        let offlineMenu = offlineActions.contextMenu(for: otherPhoto)
        offlineMenu?.update()
        try require(offlineActions.activeURL == nil && offlineMenu?.items.map(\.title) == ["Add to Favorites", "Add to Album"],
                    "An offline thumbnail offers only catalog actions")
        offlineActions.perform(.favorite)
        try await eventually("Offline favorite did not settle") { !offlineActions.isChangingFavorites }
        try require(offline.isFavorite(otherPhoto) && offlineActions.activeURL == nil,
                    "An offline photo can be marked without file access")
        resumed.removeFolder(otherID)
        let remaining = Workspace(library: offline, preferences: prefs)
        try require(remaining.folder == nil && remaining.libraryView == .allPhotos && remaining.libraryCount == 4,
                    "Removing the selected folder falls back to All Photos across launches")
        remaining.chooseLibraryFolder(rootID)
        remaining.changeLibraryView(.months)
        let missing = Workspace(library: PhotoLibrary(databaseURL: base.appendingPathComponent("Empty.sqlite"),
                                                      watchChanges: false), preferences: prefs)
        let cleared = Workspace(library: offline, preferences: prefs)
        try require(missing.folder == nil && missing.libraryView == .allPhotos && cleared.folder == nil &&
                    cleared.libraryView == .allPhotos, "Discard a stale folder preference")
        try await checkFilmstrip()
        print("Workspace navigation and editing checks passed.")
    }
}
