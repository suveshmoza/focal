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
    let motion = folder.appendingPathComponent("A.MOV")
    let video = folder.appendingPathComponent("Sunset.mp4")
    let identifier = UUID().uuidString
    try VideoFixture.writeStill(still, identifier: identifier)
    try await VideoFixture.write(motion, identifier: identifier)
    try await VideoFixture.write(video, portrait: true)
    try (motion as NSURL).setResourceValue(["Ocean"], forKey: .tagNamesKey)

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

    // A single file grant must never authorize probing its containing folder.
    precondition(model.openExternal([still]) && model.needsFolderAccess && model.liveMotion == nil)
    model.backToLibrary()
    precondition(model.handleDrop([motion, video, still, motion]))
    try await wait("The Finder set should collapse the two components into a Live Photo") {
        model.viewerReadyForActions && model.total == 2 && model.photo == still && model.liveMotion == motion && model.video.url == motion
    }
    precondition(!model.needsFolderAccess && library.folders.count == originalCount)
    precondition(!model.accessForAction(at: motion).isEmpty && model.photoActions.canEdit)
    // A focused text view must keep its cursor keys even when the viewer
    // has a next photo. Menu validation and the key monitor share this rule.
    let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 80, height: 24))
    window.contentView?.addSubview(field)
    precondition(window.makeFirstResponder(field))
    precondition(controller.controlOwnsArrows && controller.tabMovesFocus)
    window.makeFirstResponder(nil)
    field.removeFromSuperview()
    precondition(!controller.controlOwnsArrows)
    let edit = window.toolbar?.items.first { $0.itemIdentifier.rawValue == "edit" }?.view as? NSButton
    ViewerToolbar.resize(window.toolbar!.items, windowWidth: 660)
    precondition(edit?.imagePosition == .imageOnly && toolbar().last == "info")
    ViewerToolbar.resize(window.toolbar!.items, windowWidth: 1100)
    precondition(edit?.imagePosition == .imageLeading)
    let strip = await model.filmstripPage(offset: 0, limit: 3)
    precondition(strip.map(\.url) == [still, video] && strip[0].isLivePhoto)
    let originalMovie = base.appendingPathComponent("Original.MOV")
    try FileManager.default.moveItem(at: motion, to: originalMovie)
    try await VideoFixture.write(motion, identifier: UUID().uuidString)
    model.video.togglePlayback()
    try await wait("A different movie replaced the Live Photo") { model.video.phase == .failed }
    precondition(model.video.player == nil)
    try FileManager.default.removeItem(at: motion)
    try FileManager.default.moveItem(at: originalMovie, to: motion)
    let originalStill = base.appendingPathComponent("Original.jpg")
    try FileManager.default.moveItem(at: still, to: originalStill)
    try VideoFixture.writeStill(still, identifier: identifier)
    model.video.togglePlayback()
    try await wait("Motion started over a replacement still with the same identifier") { model.video.phase == .failed }
    precondition(model.video.player == nil)
    try FileManager.default.removeItem(at: still)
    try FileManager.default.moveItem(at: originalStill, to: still)
    model.video.togglePlayback()
    try await wait("The Live Photo should play in place") { nativePlayer()?.controlsStyle == AVPlayerViewControlsStyle.none }
    let firstVisit = model.photoVisit
    model.step(1)
    precondition(!model.viewerReadyForActions && model.photoActions.activeURL == nil)
    try await wait("Native movie viewer did not replace the Live Photo") {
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
    model.didDisplay(still, visit: firstVisit)
    precondition(!model.viewerReadyForActions && model.photoActions.activeURL == nil)
    precondition(model.photoActions.contextMenu(for: still) == nil)
    try await wait("Rapid navigation failed to restore the Live Photo") {
        model.viewerReadyForActions && model.video.url == motion && model.video.phase == .idle && toolbar().contains("edit")
    }
    precondition(previous?.currentItem == nil && model.photo == still && !model.viewingVideo)
    model.beginEditing()
    precondition(model.isEditing && model.video.url == nil)
    try await Task.sleep(for: .milliseconds(100))
    model.cancelEditing()
    try await wait("Live Photo control did not return after Cancel") { model.video.url == motion }
    let renamed = folder.appendingPathComponent("Beach 2.jpg")
    let grant = ScopedAccess(folder)
    try FileManager.default.moveItem(at: still, to: renamed)
    model.didRenamePhoto(from: still, to: renamed, access: grant)
    try await wait("Renaming an external still lost its movie") { model.photo == renamed && model.liveMotion == motion }
    try FileManager.default.moveItem(at: renamed, to: still)
    model.didRenamePhoto(from: renamed, to: still, access: grant)
    try await wait("Renaming back lost the Live Photo") { model.liveMotion == motion }
    model.backToLibrary()
    precondition(model.video.url == nil && model.liveMotion == nil)

    let retry = base.appendingPathComponent("Retry.mp4")
    try Data("Incomplete".utf8).write(to: retry)
    precondition(model.openExternal([retry]))
    try await wait("Unreadable video did not show a failure") { model.video.phase == .failed }
    let failedVisit = model.photoVisit
    precondition(!model.viewerReadyForActions)
    try Data(contentsOf: video).write(to: retry, options: .atomic)
    model.retryViewing(retry, visit: failedVisit)
    try await wait("Retry did not attach the new movie to the viewer") {
        model.viewerReadyForActions && model.video.phase == .ready
    }
    let retriedVisit = model.photoVisit
    model.retryViewing(retry, visit: failedVisit)
    precondition(retriedVisit != failedVisit && model.photoVisit == retriedVisit)
    precondition(history.recentDocumentURLs.filter { $0 == retry }.count == 1)
    try model.photoActions.snapshot()!.validateSource()
    model.backToLibrary()

    library.addFolders([folder])
    try await wait("Media indexing timed out") { !library.isIndexing }
    let id = library.folders.first { $0.url == folder }!.id
    model.chooseLibraryFolder(id)
    model.changeLibraryView(.allPhotos)
    model.setSort(.filename)
    model.setFilters(.init(format: .video, orientation: .portrait))
    precondition(model.libraryCount == 1 && library.page(in: model.query, offset: 0, limit: 3).first?.url == video)
    model.setFilters(.init(format: .livePhoto, finderTag: "Ocean"))
    precondition(model.libraryCount == 1 && library.finderTags(for: still) == ["Ocean"])
    precondition(model.librarySubtitle.hasPrefix("1 photo"))
    model.openFromGrid(still)
    try await wait("Indexed pair was unavailable in the viewer") { model.liveMotion == motion }
    precondition(model.total == 1 && !model.canNext)
    model.backToLibrary()
    model.setFilters(.init())
    precondition(model.librarySubtitle.hasPrefix("2 items"))
    model.selectedPhotos = PhotoSelection(urls: [still, video])
    let group = model.photoActions.contextMenu(for: still)!
    precondition(group.item(withTitle: "Share…") != nil && !group.items.contains { $0.title.hasPrefix("Export") })
    precondition(model.openExternal([still]))
    try await wait("Folder listing included both Live Photo components") { model.liveMotion == motion && model.total == 2 }
    model.step(1)
    precondition(model.photo == video)
    precondition(model.openExternal([motion]))
    try await wait("An explicitly opened MOV should remain playable") {
        model.viewerReadyForActions && model.photo == motion && model.total == 2 && model.video.phase == .ready
    }
    model.photoActions.perform(.favorite)
    try await wait("The visible Live Photo should receive the favorite") {
        !model.photoActions.isChangingFavorites && library.isFavorite(still)
    }
    precondition(!library.isFavorite(motion) && model.photoActions.favoriteStatus(for: motion) == true)
    model.backToLibrary()
    print("Video toolbar, original-file actions, Live Photo controls, scoped browsing and rapid navigation passed.")
}
