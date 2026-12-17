import AVKit

@MainActor
private final class MediaHistory: RecentPhotoHistory {
    let maximumRecentDocumentCount = 10
    var recentDocumentURLs = [URL]()
    func noteNewRecentDocumentURL(_ url: URL) { recentDocumentURLs.append(url) }
    func clearRecentDocuments(_ sender: Any?) { recentDocumentURLs.removeAll() }
}

@MainActor
func checkMediaWindow(owner: WindowCoordinator, base: URL) async throws {
    func wait(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CatalogError(message: description) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    let folder = base.appendingPathComponent("Media", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let still = folder.appendingPathComponent("Beach.jpg")
    let video = folder.appendingPathComponent("Sunset.mp4")
    try VideoFixture.writeStill(still, identifier: UUID().uuidString)
    try await VideoFixture.write(video, portrait: true)
    let controller = owner.newWindow()
    defer { controller.close() }
    let model = controller.model
    let library = model.library
    let history = MediaHistory()
    model.recents = RecentPhotos(controller: history)
    let window = controller.window!
    let originalCount = library.folders.count
    func toolbar() -> [String] { window.toolbar!.items.map { $0.itemIdentifier.rawValue } }
    func nativePlayer() -> AVPlayerView? { window.contentView?.descendant(AVPlayerView.self) }

    precondition(model.handleDrop([video, still, video]))
    precondition(model.total == 2 && model.photo == still && model.photoActions.canEdit)
    precondition(!model.needsFolderAccess && library.folders.count == originalCount)
    model.step(1)
    try await wait("Native movie viewer did not replace the photo") {
        model.photo == video && model.video.url == video && model.video.phase == .ready &&
            nativePlayer()?.controlsStyle == .floating && history.recentDocumentURLs.last == video
    }
    precondition(model.viewingVideo && !model.photoActions.canEdit && !model.photoActions.hasImage)
    precondition(!toolbar().contains("edit") && !toolbar().contains("zoom") && toolbar().last == "info")
    let anchor = model.photoActions.shareAnchor(in: window)
    precondition(anchor?.view === window.toolbar?.items.first { $0.itemIdentifier == ViewerToolbar.shareID }?.view)
    let menu = model.photoActions.contextMenu(for: video)!
    for title in ["Edit", "Copy Image", "Print…", "Rotate Right", "Export Edited Copy…"] {
        precondition(menu.item(withTitle: title) == nil)
    }
    for title in ["Share…", "Show Info", "Reveal in Finder", "Open With"] {
        precondition(menu.item(withTitle: title) != nil)
    }
    model.beginEditing()
    model.photoActions.perform(.rotateLeft)
    precondition(!model.isEditing && library.savedEdit(for: video) == PhotoEdit())
    model.toggleInfo()
    model.toggleInfo()
    precondition(history.recentDocumentURLs.filter { $0 == video }.count == 1)
    let previous = model.video.player
    model.step(-1)
    model.step(1)
    model.step(-1)
    try await wait("Rapid navigation failed to restore the photo") {
        model.video.url == nil && toolbar().contains("edit")
    }
    precondition(previous?.currentItem == nil && model.photo == still && !model.viewingVideo)
    model.backToLibrary()

    library.addFolders([folder])
    try await wait("Media indexing timed out") { !library.isIndexing }
    let id = library.folders.first { $0.url == folder }!.id
    model.chooseLibraryFolder(id)
    model.changeLibraryView(.allPhotos)
    model.setSort(.filename)
    model.setFilters(.init(format: .video, orientation: .portrait))
    precondition(model.libraryCount == 1 && library.page(in: model.query, offset: 0, limit: 3).first?.url == video)
    model.setFilters(.init())
    model.selectedPhotos = PhotoSelection(urls: [still, video])
    let group = model.photoActions.contextMenu(for: still)!
    precondition(group.item(withTitle: "Share…") != nil && !group.items.contains { $0.title.hasPrefix("Export") })
    print("Video toolbar, original-file actions, scoped browsing and rapid navigation passed.")
}
