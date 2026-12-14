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
        return tile.url == model.photo && tile.view.isAccessibilitySelected() && strip.visibleRect.contains(tile.view.frame)
    }
    try await wait("Missing first filmstrip thumbnail") { selected(0) }
    precondition(window.makeFirstResponder(strip) && strip.accessibilityLabel() == "Filmstrip")
    precondition(tile(0)?.thumbnail?.width == 16 && tile(0)?.thumbnail?.height == 32)
    precondition(strip.numberOfItems(inSection: 0) == count && strip.visibleItems().count < 30)
    model.zoom = .actual
    let scroll = strip.enclosingScrollView!
    scroll.contentView.scroll(to: CGPoint(x: strip.frame.width - scroll.contentSize.width, y: 0))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await wait("Manual scrolling didn't load the far end") { tile(count - 10)?.thumbnail != nil }
    precondition(model.photo == url(0) && model.zoom == .actual)
    precondition(tile(count - 10)!.view.accessibilityPerformPress())
    try await wait("Filmstrip press didn't move the selection") { selected(count - 10) }
    for _ in 0..<16 { model.step(1) }
    try await wait("Rapid navigation missed the last thumbnail") { selected(count - 1) }
    precondition(model.selection == url(count - 1) && strip.visibleItems().count < 30)
    window.setContentSize(NSSize(width: 280, height: Filmstrip.height))
    try await wait("Resizing hid the selected thumbnail") { strip.visibleRect.width <= 280 && selected(count - 1) }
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
    model.didRemoveFavorites([url(8)])
    try await wait("Removing a favorite left the filmstrip out of sync") { selected(0) && tile(1)?.url == url(2) }
    precondition(model.photo == url(4))
    model.openExternal([url(9), url(2)])
    try await wait("Finder selection didn't use natural order") { selected(0) && tile(1)?.url == url(9) }
    precondition(tile(1)?.view.accessibilityLabel() == "000009.png")
    precondition(tile(1)?.view.subviews.compactMap { $0 as? NSImageView }.allSatisfy(\.isHidden) == true,
                 "A recycled thumbnail kept the previous photo's heart")
    model.openExternal([url(6), url(2)])
    try await wait("Same-size Finder replacement left a stale thumbnail") { selected(0) && tile(1)?.url == url(6) }
    model.openExternal(url(0))
    precondition(!model.filmstripVisible, "An unauthorized folder should show only the opened photo")
    precondition(history.recentDocumentURLs.isEmpty, "Thumbnails polluted Open Recent")
    print("Filmstrip navigation, large-library scrolling, resizing and edited thumbnails passed.")
}
