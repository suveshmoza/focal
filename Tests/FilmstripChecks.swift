import AppKit
import SwiftUI

@MainActor private final class StripHistory: RecentPhotoHistory {
    let maximumRecentDocumentCount = 10
    var recentDocumentURLs = [URL]()
    func noteNewRecentDocumentURL(_ url: URL) { recentDocumentURLs.append(url) }
    func clearRecentDocuments(_ sender: Any?) { recentDocumentURLs.removeAll() }
}

@MainActor
func checkFilmstrip() async throws {
    checkGlide()
    let fm = FileManager.default
    let name = "Focal-filmstrip-" + UUID().uuidString
    let folder = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
    let prefs = UserDefaults(suiteName: name)!
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
        prefs.removePersistentDomain(forName: name)
        try? fm.removeItem(at: folder)
    }
    func url(_ index: Int) -> URL { folder.appendingPathComponent(String(format: "%06d.png", index)) }
    let database = folder.appendingPathComponent("Catalog.sqlite")
    let count = 100_000
    let db = try LibraryDatabase(path: database.path)
    try db.run("""
        WITH RECURSIVE seq(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM seq WHERE n+1<?)
        INSERT INTO photos(path,modified,filename) SELECT ? || printf('%06d.png',n),1,printf('%06d.png',n) FROM seq
        """, [.integer(count), .text(folder.path + "/")])
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 16, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    memset(bitmap.bitmapData!, 128, bitmap.bytesPerRow * bitmap.pixelsHigh)
    let data = bitmap.representation(using: .png, properties: [:])!
    for index in Array(0..<40) + Array((count - 40)..<count) { try data.write(to: url(index)) }
    let library = PhotoLibrary(databaseURL: database, watchChanges: false)
    let model = Workspace(library: library, preferences: prefs)
    let history = StripHistory()
    model.recents = RecentPhotos(model: model, controller: history)
    model.showsFilmstrip = true
    try library.saveEdit(PhotoEdit(geometry: [.rotateRight]), for: url(0))
    model.openFromGrid(url(0))
    precondition(model.filmstripVisible && model.total == count)

    let frame = CGRect(x: 0, y: 0, width: 680, height: Filmstrip.height)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: Filmstrip(model: model, library: library))
    window.contentView = host
    window.orderBack(nil)
    func wait(_ message: String, for predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !predicate() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CatalogError(message: message) }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    func findCollection(_ view: NSView) -> NSCollectionView? {
        if let collection = view as? NSCollectionView { return collection }
        for child in view.subviews {
            if let collection = findCollection(child) { return collection }
        }
        return nil
    }
    try await wait("Filmstrip wasn't mounted") { findCollection(host) != nil }
    let strip = findCollection(host)!
    func tile(_ i: Int) -> GridPhotoTile? { strip.item(at: IndexPath(item: i, section: 0)) as? GridPhotoTile }
    func selected(_ i: Int) -> Bool {
        guard strip.selectionIndexes == IndexSet(integer: i), let tile = tile(i), tile.thumbnail != nil else { return false }
        return tile.url == model.photo && tile.view.isAccessibilitySelected()
            && abs(strip.visibleRect.midX - tile.view.frame.midX) < 1
            && tile.view.frame.width > 60 && tile.view.alphaValue > 0.99
    }
    try await wait("Missing first filmstrip thumbnail") { selected(0) }
    precondition(window.makeFirstResponder(strip) && strip.accessibilityLabel() == "Filmstrip")
    precondition(tile(0)?.thumbnail?.width == 16 && tile(0)?.thumbnail?.height == 32)
    precondition(strip.numberOfItems(inSection: 0) == count && strip.visibleItems().count < 30)
    let scroll = strip.enclosingScrollView!
    func checkVisibleTiles() {
        precondition(scroll.contentSize == scroll.bounds.size, "Scrollbars displaced the filmstrip")
        for case let tile as GridPhotoTile in strip.visibleItems() {
            let f = tile.view.frame
            let center = CGPoint(x: f.midX, y: f.midY)
            guard strip.visibleRect.contains(center), let path = strip.indexPath(for: tile) else { continue }
            precondition(strip.indexPathForItem(at: center) == path, "Visible thumbnail outside the click area")
            let expected: CGFloat = path.item == model.position ? 1 : 0.5
            precondition(abs(tile.view.alphaValue - expected) < 0.01, "Stale brightness on a recycled thumbnail")
        }
    }
    for index in [6, 31, 34, 28, 0] {
        model.jump(to: index)
        try await wait("Missing filmstrip selection at \(index)") {
            if strip.selectionIndexes == IndexSet(integer: index) { checkVisibleTiles() }
            return selected(index)
        }
        checkVisibleTiles()
    }
    func wheel(_ vertical: Int32, horizontal: Int32 = 0, phase: CGScrollPhase? = nil) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: phase == nil ? .line : .pixel, wheelCount: 2,
                            wheel1: vertical, wheel2: horizontal, wheel3: 0)!
        if let phase {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
    }
    model.zoom = .actual
    wheel(1)
    precondition(model.position == 0 && model.zoom == .actual)
    wheel(-1)
    try await wait("A mouse wheel step should center the next photo") { selected(1) }
    precondition(model.photo == url(1) && model.zoom == .fitOrActual)
    precondition(tile(4)!.view.accessibilityPerformPress())
    try await wait("Filmstrip press didn't move the selection") { selected(4) }
    let neighbor = tile(3)!.view
    let distant = tile(1)!.view
    precondition(neighbor.alphaValue < 0.8 && distant.alphaValue < 0.8)
    precondition(distant.frame.width < neighbor.frame.width && neighbor.frame.width < tile(4)!.view.frame.width)
    precondition(neighbor.frame.maxX < tile(4)!.view.frame.minX)
    wheel(0, horizontal: 1)
    try await wait("Reversing direction should center the previous photo") { selected(3) }
    let restingX = scroll.contentView.bounds.minX
    wheel(0, horizontal: -12, phase: .began)
    precondition(model.position == 3, "A partial scroll changed the displayed photo too early")
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        precondition(scroll.contentView.bounds.minX > restingX, "Trackpad motion should follow the gesture")
    }
    wheel(0, horizontal: -18, phase: .changed)
    precondition(model.position == 4, "Trackpad deltas should accumulate")
    try await wait("Trackpad selection fell out of sync") { strip.selectionIndexes == IndexSet(integer: 4) }
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        try await wait("Magnification should pass smoothly between adjacent thumbnails") {
            guard let left = tile(3)?.view, let right = tile(4)?.view, let outer = tile(2)?.view else { return false }
            return left.frame.width > outer.frame.width && right.frame.width > left.frame.width &&
                left.frame.maxX < right.frame.minX && left.alphaValue < right.alphaValue && right.alphaValue < 1
        }
    }
    wheel(0, horizontal: 36, phase: .changed)
    wheel(0, phase: .ended)
    try await wait("Trackpad reversal should settle at the nearest photo") { selected(3) }
    wheel(0, horizontal: -14, phase: .began)
    precondition(tile(7)!.view.accessibilityPerformPress())
    wheel(0, phase: .ended)
    try await wait("An interrupted gesture overrode the chosen thumbnail") { selected(7) }
    checkVisibleTiles()
    model.jump(to: count - 10)
    try await wait("A distant jump didn't center its thumbnail") { selected(count - 10) }
    for _ in 0..<16 { model.step(1) }
    try await wait("Rapid navigation missed the last thumbnail") { selected(count - 1) }
    checkVisibleTiles()
    precondition(model.selection == url(count - 1) && strip.visibleItems().count < 30)
    wheel(-1)
    precondition(model.position == count - 1 && selected(count - 1), "Scrolling should stop at the last photo")
    window.setContentSize(NSSize(width: 280, height: Filmstrip.height))
    try await wait("Resizing hid the selected thumbnail") { strip.visibleRect.width <= 280 && selected(count - 1) }
    checkVisibleTiles()
    model.jump(to: 0, matching: url(1))
    precondition(model.position == count - 1, "A stale thumbnail navigated to a different file")
    model.jump(to: 0)
    try await wait("Return to the first photo failed") { selected(0) }
    model.beginEditing()
    model.jump(to: 2)
    precondition(!model.filmstripVisible && model.position == 0)
    model.cancelEditing()
    model.backToLibrary()
    model.search("00000", immediately: true)
    model.setSort(.dateTaken, ascending: true)
    model.openFromGrid(url(0))
    let page = await model.filmstripPage(offset: 0, limit: 32)
    precondition(page.map(\.url) == (0..<10).reversed().map(url), "Filmstrip ignored the filtered grid order")
    model.backToLibrary()
    let group = PhotoSelection(urls: [url(9), url(4), url(0)])
    model.selectedPhotos = group
    model.openFromGrid(url(9))
    model.jump(to: 2)
    try await wait("The selected set lost its original order") { selected(2) && tile(1)?.url == url(4) }
    model.backToLibrary()
    precondition(model.selectedPhotos == group)
    model.chooseLibraryFolder(nil, favorites: true)
    try await library.setFavorite(true, for: [url(2), url(4), url(8)])
    model.openFromGrid(url(8))
    try await wait("Favorites included an unrelated photo") { selected(0) && tile(1)?.url == url(4) }
    precondition(tile(0)?.view.accessibilityLabel() == "000008.png, Favorite")
    precondition(tile(0)?.view.subviews.compactMap { $0 as? NSImageView }.contains { !$0.isHidden } == true,
                 "The filmstrip did not show the favorite badge")
    try await library.setFavorite(false, for: [url(8)])
    try await wait("Removing a favorite left the filmstrip out of sync") { selected(0) && tile(1)?.url == url(2) }
    precondition(model.photo == url(4))
    model.openExternal([url(9), url(2)])
    try await wait("Finder selection didn't use natural order") { selected(0) && tile(1)?.url == url(9) }
    precondition(tile(1)?.view.accessibilityLabel() == "000009.png")
    precondition(tile(1)?.view.subviews.compactMap { $0 as? NSImageView }.allSatisfy(\.isHidden) == true,
                 "A recycled thumbnail kept the previous photo's heart")
    model.openExternal([url(6), url(2)])
    try await wait("Same-size Finder replacement left a stale thumbnail") { selected(0) && tile(1)?.url == url(6) }
    wheel(-1)
    try await wait("The last photo in a short strip should be centered") { selected(1) && model.photo == url(6) }
    model.openExternal(url(0))
    precondition(!model.filmstripVisible, "An unauthorized folder should show only the opened photo")
    precondition(history.recentDocumentURLs.isEmpty, "Thumbnails polluted Open Recent")
    print("Filmstrip navigation, large-library scrolling, resizing and edited thumbnails passed.")
}

private func checkGlide() {
    for rate in [60.0, 120.0] {
        let interval = 1 / rate
        var glide = FilmstripGlide(from: 0, to: 384)
        glide.advance(by: interval)
        precondition(glide.x > 0 && glide.x < 96, "A long click skipped the start of the glide")
        let speed = glide.velocity
        glide = FilmstripGlide(from: glide.x, to: 480, velocity: speed)
        precondition(speed > 0 && glide.velocity == speed)
        glide.advance(by: interval)
        glide = FilmstripGlide(from: glide.x, to: 0, velocity: glide.velocity)
        for _ in 0..<Int(rate * 0.3) {
            let previous = glide.x
            glide.advance(by: interval)
            precondition(glide.x >= 0 && glide.x <= previous, "A reversal overshot the selected photo")
        }
        precondition(glide.x == 0 && glide.velocity == 0, "The strip did not finish centering")
    }
}
