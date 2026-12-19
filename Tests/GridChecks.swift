import AppKit
import SwiftUI

@MainActor private final class Interaction: ObservableObject {
    @Published var selectedPhotos = PhotoSelection()
    var selection: URL? {
        get { selectedPhotos.primary }
        set { selectedPhotos = PhotoSelection(newValue) }
    }
    @Published var folder: UUID?
    @Published var search = ""
    @Published var ascending = false
    @Published var overlap = EdgeInsets()
    @Published var gridVisible = true
    @Published var browsingDates = false
    @Published var showsFilenames = true
    var opened: URL?
    var restored: (url: URL, frame: CGRect)?
}

private struct GridHarness: View {
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var interaction: Interaction
    let pipeline: ImagePipeline
    var body: some View {
        let query = LibraryQuery(folder: interaction.folder, search: interaction.search, ascending: interaction.ascending)
        PhotoGrid(library: library, query: query, cellSize: 140,
                  overlap: interaction.overlap, selection: $interaction.selectedPhotos,
                  isPresented: interaction.gridVisible, isBrowsingDates: interaction.browsingDates,
                  showsFilenames: interaction.showsFilenames,
                  imagePipeline: pipeline, onRestoredTile: { tile in
            guard let url = tile.url, let root = tile.view.window?.contentView else { return }
            interaction.restored = (url, tile.thumbnailFrame(in: root))
        }, onOpen: { interaction.opened = $0 }, photoMenu: { url in
            precondition(interaction.selection == url, "The grid must select the photo before preparing its menu")
            return NSMenu(title: url.lastPathComponent)
        }, photoDrag: { $0.lastPathComponent as NSString })
    }
}

@main private enum GridChecks {
    static let total = 100_000

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Focal-grid-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let databaseURL = scratch.appendingPathComponent("catalog.sqlite")
        let imageFolder = scratch.appendingPathComponent("fixture")
        try FileManager.default.createDirectory(at: imageFolder, withIntermediateDirectories: false)
        let samples = stride(from: 0, through: 99_000, by: 3_000).map { $0 } + [total - 1]
        try seed(databaseURL, imageFolder, samples: samples)
        let openStarted = ProcessInfo.processInfo.systemUptime
        let library = PhotoLibrary(databaseURL: databaseURL, watchChanges: false)
        precondition(library.count(in: nil) == total)
        let interaction = Interaction()
        let pipeline = ImagePipeline(thumbnailDirectory: scratch.appendingPathComponent("thumbnails"))
        let hosting = NSHostingView(rootView: GridHarness(library: library, interaction: interaction, pipeline: pipeline))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pane = NSView(frame: window.contentLayoutRect)
        hosting.frame = pane.bounds
        hosting.autoresizingMask = [.width, .height]
        pane.addSubview(hosting)
        window.contentView = pane
        // Give AppKit an onscreen window so it can draw layer-backed thumbnails.
        // Ordering it without activation leaves the current app's focus alone.
        window.center()
        window.orderFrontRegardless()
        // Measure the warm catalog from opening its connection through the first
        // window with a decoded, drawable thumbnail, including main-loop work.
        let timeout = openStarted + 5
        while !hasDrawableThumbnail(in: hosting) {
            guard ProcessInfo.processInfo.systemUptime < timeout else {
                let items = findCollection(in: hosting)?.visibleItems().compactMap { $0 as? GridPhotoTile } ?? []
                fatalError("First thumbnail did not draw in the grid (\(items.count) visible tiles, "
                           + "\(items.filter { $0.thumbnail != nil }.count) decoded, window: \(window.occlusionState))")
            }
            spin(for: 0.002)
        }
        let windowSeconds = ProcessInfo.processInfo.systemUptime - openStarted
        hosting.layoutSubtreeIfNeeded()
        guard let collection = findCollection(in: hosting),
              let layout = collection.collectionViewLayout as? PhotoGridLayout,
              let scroll = collection.enclosingScrollView else { fatalError("Grid was not mounted") }
        precondition(collection.numberOfItems(inSection: 0) == total)
        precondition(window.firstResponder === collection, "Grid shortcuts must work before the first click")
        let viewport = scroll.contentSize
        precondition(viewport.width > 900 && viewport.height > 600)
        let first = IndexPath(item: 0, section: 0)
        precondition(layout.layoutAttributesForItem(at: first) != nil)

        var elapsed: [Double] = []
        var maxVisible = 0
        for index in samples {
            let target = IndexPath(item: index, section: 0)
            let started = ProcessInfo.processInfo.systemUptime
            collection.scrollToItems(at: [target], scrollPosition: .centeredVertically)
            collection.layoutSubtreeIfNeeded()
            let visible = collection.visibleItems()
            elapsed.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
            precondition(!visible.isEmpty && visible.count < 120, "Collection created too many views")
            maxVisible = max(maxVisible, visible.count)
            guard let frame = layout.layoutAttributesForItem(at: target)?.frame,
                  collection.visibleRect.intersects(frame) else { fatalError("Scroll missed item " + String(index)) }
            spin(for: 0.008)
        }
        let lastURL = url(total - 1, imageFolder)
        interaction.selection = lastURL
        spin(for: 0.03)
        precondition(collection.selectionIndexPaths.first?.item == total - 1)
        let lastPosition = collection.visibleRect.minY
        let last = IndexPath(item: total - 1, section: 0)
        for show in [false, true] {
            interaction.showsFilenames = show
            spin(for: 0.04)
            precondition(collection.visibleRect.contains(layout.layoutAttributesForItem(at: last)!.frame),
                         "Changing captions lost the bottom row")
        }
        for width: CGFloat in [760, 1000] {
            hosting.setFrameSize(NSSize(width: width, height: pane.bounds.height))
            spin(for: 0.02)
            precondition(collection.selectionIndexPaths.contains(last))
            precondition(collection.visibleRect.contains(layout.layoutAttributesForItem(at: last)!.frame),
                         "Sidebar lost the final row")
        }
        interaction.selection = url(total - 2, imageFolder)
        spin(for: 0.03)
        precondition(abs(lastPosition - collection.visibleRect.minY) < 1, "Nearby selection moved the viewport")
        key(36, "\r", in: collection, window: window)
        precondition(interaction.opened == interaction.selection, "Return did not open selected file")
        key(123, "\u{F702}", in: collection, window: window)
        precondition(interaction.selection == url(total - 3, imageFolder), "Left arrow did not move selection")
        interaction.selection = url(0, imageFolder)
        spin(for: 0.25)
        guard collection.visibleRect.minY < viewport.height && collection.selectionIndexPaths.contains(first) else {
            fatalError("Selection reveal failed: origin " + String(describing: collection.visibleRect.origin)
                       + ", selected " + String(describing: collection.selectionIndexPaths.first))
        }
        guard let tile = collection.item(at: first) as? GridPhotoTile else { fatalError("First tile is missing") }
        precondition(tile.view.accessibilityLabel() == "000000.png")
        precondition(tile.view.accessibilityPerformPress() && interaction.opened == interaction.selection)
        let openedIndex = 30_000
        interaction.selection = url(openedIndex, imageFolder)
        spin(for: 0.03)
        interaction.showsFilenames = false
        spin(for: 0.04)
        key(125, "\u{F701}", in: collection, window: window)
        spin(for: 0.04)
        let edge = IndexPath(item: openedIndex + layout.columns, section: 0)
        precondition(collection.visibleRect.contains(layout.layoutAttributesForItem(at: edge)!.frame))
        interaction.showsFilenames = true
        spin(for: 0.04)
        precondition(collection.visibleRect.contains(layout.layoutAttributesForItem(at: edge)!.frame),
                     "Showing filenames clipped the selected row at the bottom of the viewport")
        interaction.selection = url(openedIndex, imageFolder)
        spin(for: 0.03)
        collection.scrollToItems(at: [IndexPath(item: openedIndex, section: 0)], scrollPosition: .centeredVertically)
        spin(for: 0.03)
        let savedY = scroll.contentView.documentVisibleRect.minY
        // Simulate the split view moving on both sides of a column threshold.
        // A fixed scroll offset here would display completely different photos.
        let columns = layout.columns
        let thumbnailSide = layout.thumbnailSide
        let anchor = IndexPath(item: openedIndex, section: 0)
        let start = layout.layoutAttributesForItem(at: anchor)!.frame
        let anchorY = start.minY - savedY
        for show in [false, true] {
            interaction.showsFilenames = show
            spin(for: 0.04)
            let frame = layout.layoutAttributesForItem(at: anchor)!.frame
            precondition(frame.height == frame.width + (show ? GridPhotoTile.captionHeight : 0))
            precondition(abs(frame.minY - scroll.contentView.documentVisibleRect.minY - anchorY) < 1,
                         "Toggling filenames moved the selected row")
            guard let tile = collection.item(at: anchor) as? GridPhotoTile else { fatalError("Lost the selected tile") }
            let name = url(openedIndex, imageFolder).lastPathComponent
            precondition(tile.view.accessibilityLabel() == name && tile.view.toolTip == name)
            precondition(tile.draggingImageComponents.first?.contents != nil)
            precondition(tile.view.subviews.compactMap { $0 as? NSTextField }.first?.isHidden == !show)
            precondition(collection.selectionIndexPaths == [anchor] && window.firstResponder === collection)
        }
        func menu(at point: CGPoint, controlClick: Bool = false) -> NSMenu? {
            let event = NSEvent.mouseEvent(with: controlClick ? .leftMouseDown : .rightMouseDown,
                                          location: collection.convert(point, to: nil),
                                          modifierFlags: controlClick ? .control : [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1)!
            return collection.menu(for: event)
        }
        let adjacent = IndexPath(item: openedIndex + 1, section: 0)
        let frame = layout.layoutAttributesForItem(at: adjacent)!.frame
        let point = CGPoint(x: start.midX, y: start.midY)
        interaction.opened = nil
        let previousMenu = menu(at: CGPoint(x: frame.midX, y: frame.midY))
        precondition(collection.item(at: adjacent)?.view.isAccessibilitySelectorAllowed(
            #selector(NSView.accessibilityPerformShowMenu)) == true)
        precondition(previousMenu?.title == url(adjacent.item, imageFolder).lastPathComponent)
        precondition(collection.selectionIndexPaths == [adjacent] && window.firstResponder === collection)
        precondition(menu(at: CGPoint(x: 2, y: frame.midY)) == nil, "Blank space must not target the last selection")
        precondition(collection.selectionIndexPaths == [adjacent])
        precondition(menu(at: point, controlClick: true)?.title == url(openedIndex, imageFolder).lastPathComponent)
        precondition(collection.selectionIndexPaths == [anchor] && interaction.opened == nil)
        func click(_ index: Int, modifiers: NSEvent.ModifierFlags) {
            let frame = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))!.frame
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: collection.convert(point, to: nil),
                                          modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            collection.mouseDown(with: event)
        }
        click(openedIndex + 2, modifiers: .command)
        precondition(interaction.selectedPhotos.urls == [url(openedIndex, imageFolder), url(openedIndex + 2, imageFolder)])
        click(openedIndex + 2, modifiers: .command)
        precondition(interaction.selectedPhotos.count == 1)
        click(openedIndex + 2, modifiers: .shift)
        let range = (openedIndex...openedIndex + 2).map { url($0, imageFolder) }
        precondition(interaction.selectedPhotos.urls == range)
        func draggedName(_ index: Int) -> String? {
            let path = IndexPath(item: index, section: 0)
            return collection.delegate?.collectionView?(collection, pasteboardWriterForItemAt: path) as? String
        }
        precondition((openedIndex...openedIndex + 2).compactMap(draggedName) == range.map(\.lastPathComponent))
        precondition(interaction.selectedPhotos.urls == range, "Preparing promised files collapsed the selection")
        key(123, "\u{F702}", in: collection, window: window, modifiers: .shift)
        precondition(interaction.selectedPhotos.urls == Array(range.prefix(2)))
        key(124, "\u{F703}", in: collection, window: window, modifiers: .shift)
        precondition(interaction.selectedPhotos.urls == range)
        precondition(menu(at: point)?.title == range.first?.lastPathComponent)
        precondition(interaction.selectedPhotos.urls == range, "Right-click collapsed an existing selection")
        key(36, "\r", in: collection, window: window)
        precondition(interaction.opened == range.first && interaction.selectedPhotos.urls == range)
        interaction.gridVisible = false
        spin(for: 0.03)
        precondition(draggedName(openedIndex) == nil, "A hidden grid must not supply drag items")
        interaction.gridVisible = true
        spin(for: 0.04)
        precondition(collection.selectionIndexPaths.count == 3 && interaction.selectedPhotos.urls == range)
        precondition(abs(savedY - scroll.contentView.documentVisibleRect.minY) < 1, "Opening a selection lost its position")
        key(53, "\u{1b}", in: collection, window: window)
        precondition(interaction.selectedPhotos.count == 0 && collection.selectionIndexPaths.isEmpty)
        click(openedIndex + 2, modifiers: .command)
        click(openedIndex + 3, modifiers: .command)
        precondition(menu(at: point)?.title == range.first?.lastPathComponent && interaction.selectedPhotos.count == 1,
                     "Right-click outside the selection should replace the group")
        for width: CGFloat in [940, 830, 760, 830, 940, 1000] {
            hosting.frame = NSRect(x: pane.bounds.width - width, y: 0, width: width, height: pane.bounds.height)
            spin(for: 0.02)
            let frame = layout.layoutAttributesForItem(at: anchor)!.frame
            let visible = scroll.contentView.documentVisibleRect
            precondition(layout.columns == columns, "Sidebar changed row membership")
            precondition(layout.thumbnailSide == thumbnailSide, "Sidebar changed the requested thumbnail size")
            precondition(width == 1000 ? frame == start : frame.width < start.width, "Tile did not follow the divider")
            precondition(frame.intersects(visible), "Sidebar lost the visible photo")
        }
        precondition(abs(savedY - scroll.contentView.documentVisibleRect.minY) < 1, "Sidebar moved the viewport")
        func waitForRestoredThumbnail(_ expected: URL) {
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            while interaction.restored?.url != expected {
                precondition(ProcessInfo.processInfo.systemUptime < deadline,
                             "The grid did not restore the selected thumbnail after resizing")
                spin(for: 0.01)
            }
        }
        for returningIndex in [openedIndex, openedIndex + 50] {
            interaction.restored = nil
            interaction.gridVisible = false
            spin(for: 0.03)
            precondition(menu(at: point) == nil, "The inactive grid must not offer photo actions")
            window.setContentSize(NSSize(width: 1250, height: 680))
            spin(for: 0.03)
            let returningURL = url(returningIndex, imageFolder)
            interaction.selection = returningURL
            spin(for: 0.03)
            interaction.gridVisible = true
            // Apply the transient layout and return to the old width before the
            // next run-loop turn can retire restoration for a permanent resize.
            hosting.layoutSubtreeIfNeeded()
            window.setContentSize(NSSize(width: 1000, height: 680))
            hosting.layoutSubtreeIfNeeded()
            waitForRestoredThumbnail(returningURL)
            let path = IndexPath(item: returningIndex, section: 0)
            let bounds = scroll.contentView.documentVisibleRect
            precondition(layout.layoutAttributesForItem(at: path)!.frame.intersects(bounds), "Returned selection is offscreen")
            precondition(collection.selectionIndexPaths.contains(path), "Returned selection differs from the photo")
            precondition(window.firstResponder === collection, "Grid did not regain keyboard focus")
            let cell = layout.layoutAttributesForItem(at: path)!.frame
            let imageFrame = CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: cell.width)
            precondition(interaction.restored?.frame == collection.convert(imageFrame, to: pane),
                         "Return animation missed the square thumbnail after the sidebar reflow")
            if returningIndex == openedIndex { precondition(abs(savedY - bounds.minY) < 1, "Scroll position was lost") }
        }
        // A permanent resize while viewing must not leave a pending scroll
        // restoration that snaps back on the next sidebar movement.
        interaction.gridVisible = false
        spin(for: 0.04)
        window.setContentSize(NSSize(width: 1200, height: 680))
        spin(for: 0.04)
        interaction.restored = nil
        interaction.gridVisible = true
        waitForRestoredThumbnail(url(openedIndex + 50, imageFolder))
        collection.scrollToItems(at: [first], scrollPosition: .top)
        spin(for: 0.04)
        window.setContentSize(NSSize(width: 1000, height: 680))
        spin(for: 0.06)
        precondition(scroll.contentView.documentVisibleRect.minY < 30, "Stale grid restoration after resize")

        // Simulate toolbar and footer overlap in this borderless test window.
        let insets = EdgeInsets(top: 52, leading: 0, bottom: 33, trailing: 0)
        interaction.overlap = insets
        interaction.browsingDates = true
        spin(for: 0.03)
        precondition(window.firstResponder === window, "Hiding the grid should release focus without selecting another control")
        precondition(scroll.contentInsets.top == insets.top && scroll.contentInsets.bottom == insets.bottom)
        precondition(scroll.isHidden && scroll.isAccessibilityHidden(), "The hidden photo grid should be out of the accessibility tree")
        precondition(menu(at: point) == nil, "Date covers must not expose the underlying photo menu")
        precondition(draggedName(openedIndex) == nil, "Date covers must not drag a hidden photo")
        let monthStart = 60_000
        interaction.selection = url(monthStart, imageFolder)
        interaction.browsingDates = false
        spin(for: 0.05)
        precondition(window.firstResponder === collection, "Returning from a date view should restore grid focus")
        let selectedMonth = IndexPath(item: monthStart, section: 0)
        precondition(!scroll.isHidden && collection.selectionIndexPaths.contains(selectedMonth))
        func checkSidebarResize(_ check: () -> Void) {
            for width: CGFloat in [1000, 760, 1000] {
                hosting.setFrameSize(NSSize(width: width, height: pane.bounds.height))
                spin(for: 0.02)
                check()
            }
        }
        checkSidebarResize {
            let monthFrame = layout.layoutAttributesForItem(at: selectedMonth)!.frame
            precondition(abs(scroll.contentView.documentVisibleRect.minY + insets.top - monthFrame.minY) < 1,
                         "Month jump should keep the selected row below the toolbar as the sidebar moves")
        }
        for code: UInt16 in [126, 125, 125, 125, 125] {
            key(code, code == 126 ? "\u{F700}" : "\u{F701}", in: collection, window: window)
            let frame = layout.layoutAttributesForItem(at: collection.selectionIndexPaths.first!)!.frame
            let bounds = scroll.contentView.documentVisibleRect
            precondition(frame.minY >= bounds.minY + insets.top && frame.maxY <= bounds.maxY - insets.bottom,
                         "Keyboard navigation left the selected photo behind controls")
        }
        interaction.selection = lastURL
        spin(for: 0.03)
        checkSidebarResize {
            let lastFrame = layout.layoutAttributesForItem(at: last)!.frame
            precondition(lastFrame.maxY <= scroll.contentView.documentVisibleRect.maxY - insets.bottom,
                         "Sidebar moved the final row behind the footer")
        }
        interaction.selection = nil
        interaction.folder = UUID()
        spin(for: 0.03)
        interaction.folder = nil
        spin(for: 0.03)
        checkSidebarResize {
            precondition(abs(scroll.contentView.documentVisibleRect.minY + insets.top) < 1,
                         "Folder changes should reveal the first row below the toolbar")
        }
        interaction.search = "00000"
        spin(for: 0.04)
        precondition(collection.numberOfItems(inSection: 0) == 10)
        collection.selectAll(nil)
        precondition(interaction.selectedPhotos.urls == (0..<10).map { url($0, imageFolder) })
        interaction.ascending = true
        let reorderedBy = ProcessInfo.processInfo.systemUptime + 3
        while interaction.selectedPhotos.urls.first != url(9, imageFolder) {
            precondition(ProcessInfo.processInfo.systemUptime < reorderedBy, "Selection did not follow sort order")
            spin(for: 0.01)
        }
        precondition(interaction.selectedPhotos.urls == (0..<10).reversed().map { url($0, imageFolder) })
        precondition(draggedName(0) == url(9, imageFolder).lastPathComponent)
        interaction.selection = nil
        interaction.search = ""
        interaction.ascending = false
        spin(for: 0.04)
        interaction.opened = nil
        let started = ProcessInfo.processInfo.systemUptime
        collection.selectAll(nil)
        let selectedAt = ProcessInfo.processInfo.systemUptime
        key(36, "\r", in: collection, window: window)
        while interaction.selectedPhotos.count < total {
            precondition(ProcessInfo.processInfo.systemUptime - started < 8, "Bulk selection did not settle")
            spin(for: 0.01)
        }
        precondition(interaction.selectedPhotos.urls.first == url(0, imageFolder))
        precondition(interaction.selectedPhotos.urls.last == lastURL)
        precondition(draggedName(total - 1) == lastURL.lastPathComponent)
        precondition(interaction.opened == interaction.selection, "Return during Select All lost the open request")
        precondition(collection.visibleItems().count < 120, "Select All instantiated off-screen cells")
        print(String(format: "Select All across %d photos: %.2f ms on main, %.3f s to resolve URLs.",
                     total, (selectedAt - started) * 1000, ProcessInfo.processInfo.systemUptime - started))
        key(53, "\u{1b}", in: collection, window: window)
        collection.selectAll(nil)
        key(53, "\u{1b}", in: collection, window: window)
        spin(for: 0.05)
        precondition(interaction.selectedPhotos.count == 0 && collection.selectionIndexPaths.isEmpty)
        checkRAWBadge(in: pane, folder: imageFolder, pipeline: pipeline)
        checkAnimationBadge(in: pane, folder: imageFolder, pipeline: pipeline)
        try checkReplacement(in: pane, folder: imageFolder, pipeline: pipeline)
        let query = LibraryQuery()
        let crossingPage = library.browsingPage(in: query, offset: 126, limit: 4)
        precondition(crossingPage == library.page(in: query, offset: 126, limit: 4))
        precondition(library.browsingPage(in: query, offset: 127, limit: 1).first == crossingPage[1])
        let reversed = LibraryQuery(ascending: true)
        precondition(library.browsingPage(in: reversed, offset: 127, limit: 1) == library.page(in: reversed, offset: 127, limit: 1))
        let sorted = elapsed.sorted()
        let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
        print(String(format: "Warm catalog open to first drawable thumbnail in a new window: %.3f s.", windowSeconds))
        print(String(format: "%d synthetic rows, %d AppKit scroll jumps, up to %d visible tiles, median %.2f ms, p95 %.2f ms (main-thread scroll/layout; thumbnail decoding is asynchronous).",
                     total, elapsed.count, maxVisible, sorted[sorted.count / 2], p95))
    }

    @MainActor static func checkReplacement(in pane: NSView, folder: URL, pipeline: ImagePipeline) throws {
        let db = try LibraryDatabase(path: folder.appendingPathComponent("replacement.sqlite").path)
        let photo = folder.appendingPathComponent("Current.png")
        let fixture = folder.appendingPathComponent("source.png")
        let tile = GridPhotoTile()
        pane.addSubview(tile.view)
        defer { tile.clear(); tile.view.removeFromSuperview() }
        var previous: CGImage?
        for identity in ["first", "second"] {
            try FileManager.default.copyItem(at: fixture, to: photo)
            try db.run("INSERT OR REPLACE INTO photos(path,modified,identity) VALUES(?,1,?)",
                       [.text(photo.path), .text(identity)])
            let item = try db.page(in: nil, offset: 0, limit: 1)[0]
            let period = try db.periods(in: nil, by: .month, calendar: .current)[0]
            precondition(item.sourceIdentity == identity && period.cover == item)
            tile.display(item, edit: PhotoEdit(), pixels: 64, pipeline: pipeline) {}
            precondition(tile.thumbnail == nil, "A visible tile retained the previous file’s pixels")
            let deadline = Date().addingTimeInterval(3)
            while tile.thumbnail == nil && Date() < deadline { spin(for: 0.01) }
            guard let current = tile.thumbnail else { preconditionFailure("Missing replacement preview") }
            precondition(previous !== current)
            previous = current
            try FileManager.default.moveItem(at: photo, to: folder.appendingPathComponent(identity + ".png"))
        }
    }

    @MainActor static func checkRAWBadge(in pane: NSView, folder: URL, pipeline: ImagePipeline) {
        let tile = GridPhotoTile()
        pane.addSubview(tile.view)
        defer { tile.clear(); tile.view.removeFromSuperview() }
        let raw = PhotoItem(url: folder.appendingPathComponent("Trip.DNG"), modified: .distantPast, isFavorite: true)
        let png = PhotoItem(url: url(0, folder), modified: .distantPast)
        func display(_ item: PhotoItem, side: CGFloat, caption: Bool = false) {
            tile.view.frame = NSRect(x: 0, y: 0, width: side, height: side + (caption ? GridPhotoTile.captionHeight : 0))
            tile.display(item, edit: PhotoEdit(), pixels: 128, pipeline: pipeline, showsFilenames: caption) { }
            tile.view.layoutSubtreeIfNeeded()
        }
        func badges() -> [NSTextField] {
            tile.view.subviews.compactMap { $0 as? NSTextField }.filter { $0.stringValue == "RAW" }
        }
        display(png, side: 100)
        precondition(badges().isEmpty, "Ordinary thumbnails should not allocate a RAW badge")
        display(raw, side: 100)
        guard let badge = badges().first else { fatalError("Missing RAW badge with filenames hidden") }
        precondition(!badge.isHidden && !badge.isAccessibilityElement())
        precondition(tile.view.accessibilityLabel() == "Trip.DNG, RAW, Favorite")
        precondition(badge.frame.maxX == 95 && badge.frame.maxY == 95)
        display(raw, side: 48)
        precondition(badge.isHidden, "The badge must not obscure filmstrip thumbnails")
        display(raw, side: 140, caption: true)
        tile.isSelected = true
        tile.isSelected = false
        let caption = tile.view.subviews.compactMap { $0 as? NSTextField }.first { $0 !== badge }
        precondition(caption?.textColor == NSColor.labelColor, "Filename contrast must survive deselection")
        precondition(!badge.isHidden && badge.frame.maxX == 135 && badge.frame.maxY == tile.view.bounds.maxY - 5)
        display(png, side: 140)
        precondition(badge.isHidden && tile.view.accessibilityLabel() == "000000.png")
        display(raw, side: 140)
        precondition(!badge.isHidden && badges().count == 1)
        tile.prepareForReuse()
        precondition(badge.isHidden && tile.view.accessibilityLabel() == nil)
    }

    @MainActor static func checkAnimationBadge(in pane: NSView, folder: URL, pipeline: ImagePipeline) {
        let tile = GridPhotoTile()
        pane.addSubview(tile.view)
        defer { tile.clear(); tile.view.removeFromSuperview() }
        tile.view.frame = NSRect(x: 0, y: 0, width: 120, height: 120)
        var item = PhotoItem(url: folder.appendingPathComponent("Moving.gif"), modified: .distantPast, isAnimated: true)
        tile.display(item, edit: PhotoEdit(), pixels: 100, pipeline: pipeline) {}
        tile.view.layoutSubtreeIfNeeded()
        let icons = tile.view.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
        precondition(icons.count == 1 && tile.view.accessibilityLabel() == "Moving.gif, Animated")
        item.isAnimated = false
        tile.display(item, edit: PhotoEdit(), pixels: 100, pipeline: pipeline) {}
        precondition(icons[0].isHidden && tile.view.accessibilityLabel() == "Moving.gif")
        let live = PhotoItem(url: folder.appendingPathComponent("Surf.heic"), modified: .distantPast, isLivePhoto: true)
        tile.display(live, edit: PhotoEdit(), pixels: 100, pipeline: pipeline) {}
        precondition(!icons[0].isHidden && tile.view.accessibilityLabel() == "Surf.heic, Live Photo")
        let movie = PhotoItem(url: folder.appendingPathComponent("Wake.MOV"), modified: .distantPast)
        tile.display(movie, edit: PhotoEdit(), pixels: 100, pipeline: pipeline) {}
        precondition(!icons[0].isHidden && tile.view.accessibilityLabel() == "Wake.MOV, Video")
        tile.prepareForReuse()
        precondition(icons[0].isHidden && tile.view.accessibilityLabel() == nil)
    }

    static func url(_ index: Int, _ folder: URL) -> URL {
        folder.appendingPathComponent(String(format: "%06d.png", index))
    }

    static func seed(_ databaseURL: URL, _ folder: URL, samples: [Int]) throws {
        let db = try LibraryDatabase(path: databaseURL.path)
        try db.run("""
            WITH RECURSIVE seq(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM seq WHERE n+1<?)
            INSERT INTO photos(path, modified, filename) SELECT ? || printf('%06d.png',n), 1, printf('%06d.png',n) FROM seq
            """, [.integer(total), .text(folder.path + "/")])
        let source = folder.appendingPathComponent("source.png")
        let raster = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        memset(raster.bitmapData!, 0xBB, raster.bytesPerRow * raster.pixelsHigh)
        try raster.representation(using: .png, properties: [:])!.write(to: source)
        // Only the rows that can enter a tested viewport need on-disk images.
        for index in samples {
            for row in max(0, index - 64)...min(total - 1, index + 64) {
                try FileManager.default.linkItem(at: source, to: url(row, folder))
            }
        }
    }

    @MainActor static func findCollection(in view: NSView) -> NSCollectionView? {
        if let collection = view as? NSCollectionView { return collection }
        for child in view.subviews {
            if let collection = findCollection(in: child) { return collection }
        }
        return nil
    }

    @MainActor static func hasDrawableThumbnail(in hosting: NSView) -> Bool {
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let collection = findCollection(in: hosting) else { return false }
        return collection.visibleItems().contains { item in
            item.view.subviews.contains { view in
                guard view.wantsUpdateLayer, let contents = view.layer?.contents else { return false }
                return CFGetTypeID(contents as CFTypeRef) == CGImage.typeID
            }
        }
    }

    @MainActor static func spin(for seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor static func key(_ code: UInt16, _ text: String, in collection: NSCollectionView, window: NSWindow,
                               modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: text,
                                     charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        collection.keyDown(with: event)
    }
}
