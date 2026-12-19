import AppKit

@MainActor
private final class ShareToolbar: NSObject, NSToolbarDelegate {
    let actions: PhotoActions

    init(_ actions: PhotoActions) { self.actions = actions }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, ViewerToolbar.shareID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        id == ViewerToolbar.shareID ? ViewerToolbar.shareItem(actions: actions) : nil
    }
}

@main @MainActor
struct PhotoActionChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("Focal-Actions-\(UUID())", isDirectory: true)
        let root = base.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let image = root.appendingPathComponent("Photo.png")
        let external = base.appendingPathComponent("Finder.png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
        try png.write(to: image)
        try png.write(to: external)
        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("db.sqlite"), watchChanges: false)
        let model = Workspace(library: library)
        let actions = model.photoActions
        var windows = [PhotoSelection]()
        model.openInNewWindow = { request in
            guard case .photos(let selection) = request else { preconditionFailure("Expected a photo request") }
            windows.append(selection)
        }
        let fileMenu = NSMenu(title: "File")
        actions.addOpenInNewWindow(to: fileMenu)
        actions.addPrint(to: fileMenu)
        actions.openWith.add(to: fileMenu)
        func checkFileActions(enabled: Bool, canOpen: Bool? = nil) {
            actions.openWith.updateAvailability(in: fileMenu)
            fileMenu.update()
            precondition(fileMenu.item(withTitle: "Open in New Window")?.isEnabled == (canOpen ?? enabled))
            precondition(fileMenu.item(withTitle: "Print…")?.isEnabled == enabled)
            precondition(fileMenu.item(withTitle: "Open With")?.isEnabled == enabled)
        }
        checkFileActions(enabled: false)
        let rotateMenu = NSMenu(title: "Edit")
        actions.addRotation(to: rotateMenu)
        rotateMenu.update()
        precondition(rotateMenu.items.count == 2 && rotateMenu.items.allSatisfy { !$0.isEnabled })
        let sharingMenu = NSMenu(title: "Share")
        actions.addSharing(to: sharingMenu)
        sharingMenu.update()
        precondition(sharingMenu.items.count == 2 && sharingMenu.items.allSatisfy { !$0.isEnabled })
        precondition(actions.snapshot() == nil)
        library.addFolders([root])
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while library.isIndexing {
            precondition(ProcessInfo.processInfo.systemUptime < deadline)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let selected = image.resolvingSymlinksInPath()
        model.selection = selected
        try library.saveEdit(PhotoEdit(exposure: 0.5), for: selected)
        let grid = actions.snapshot()!
        checkFileActions(enabled: true)
        precondition(grid.url == selected && grid.edit.exposure == 0.5)
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy(\.isEnabled), "A grid photo should allow sharing and export")
        precondition(sharingMenu.items.last?.keyEquivalent == "e" && sharingMenu.items.last?.keyEquivalentModifierMask == [.shift, .command])
        checkMenus(model, selected: selected)
        precondition(windows == [PhotoSelection(selected), PhotoSelection(selected)],
                     "The grid and viewer menus must both open the photo they were created for")
        let second = root.appendingPathComponent("Second.png").resolvingSymlinksInPath()
        try png.write(to: second)
        let group = PhotoSelection(urls: [selected, second], primary: second)
        model.selectedPhotos = group
        checkFileActions(enabled: false, canOpen: true)
        fileMenu.performActionForItem(at: fileMenu.indexOfItem(withTitle: "Open in New Window"))
        precondition(windows.last == group && model.photo == nil && model.selectedPhotos == group)
        rotateMenu.update()
        precondition(rotateMenu.items.allSatisfy { !$0.isEnabled })
        precondition(actions.snapshot() == nil && actions.hasSelection)
        let menu = actions.contextMenu(for: second)!
        menu.update()
        precondition(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                     == ["Open", "Open in New Window", "Play Slideshow", "Add to Favorites", "Add to Album",
                         "Share…", "Export 2 Photos…", "Reveal in Finder", "Move to Trash"])
        let slideshow = menu.item(withTitle: "Play Slideshow")!
        precondition(slideshow.keyEquivalent == "p" && slideshow.keyEquivalentModifierMask == [.command, .option])
        precondition(slideshow.representedObject as? PhotoSelection == group)
        precondition(menu.item(withTitle: "Export 2 Photos…")?.keyEquivalentModifierMask == [.command, .shift])
        precondition(menu.item(withTitle: "Move to Trash")?.keyEquivalentModifierMask == .command)
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy(\.isEnabled) && sharingMenu.items[1].title == "Export 2 Photos…")
        let batch = try await actions.targets(for: group, access: model.accessForAction(at: selected))
        model.selection = selected
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Open in New Window"))
        precondition(windows.count == 4 && windows.last == group && model.selectedPhotos == PhotoSelection(selected)
                     && model.photo == nil, "Keep the clicked group in grid order without changing the source window")
        precondition(batch.map(\.url) == [selected, second])
        precondition(batch.map(\.edit.exposure) == [0.5, 0])
        try await PhotoActions.reveal(batch) { precondition($0 == group.urls) }
        let providers = batch.map(PhotoShare.provider(for:))
        precondition(providers.count == 2 && providers.last?.suggestedName == "Second.png")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Open"))
        precondition(model.photo == second && model.total == 2 && model.position == 1)
        precondition(actions.snapshot()?.url == second, "Viewer actions apply only to the displayed photo")
        model.step(-1)
        model.backToLibrary()
        precondition(model.selectedPhotos == group)
        model.selection = selected
        model.changeLibraryView(.months)
        checkFileActions(enabled: false)
        rotateMenu.update()
        precondition(rotateMenu.items.allSatisfy { !$0.isEnabled })
        precondition(actions.contextMenu(for: selected) == nil)
        precondition(actions.snapshot() == nil, "Hidden grid selection must not receive actions")
        model.openExternal(external)
        rotateMenu.update()
        precondition(rotateMenu.items.allSatisfy(\.isEnabled))
        checkShareAnchor(actions)
        let finder = actions.snapshot()!
        checkFileActions(enabled: true)
        precondition(finder.url == external.resolvingSymlinksInPath() && model.needsFolderAccess)
        let finderMenu = actions.contextMenu(for: finder.url)!
        finderMenu.update()
        precondition(finderMenu.item(withTitle: "Add to Favorites")?.isEnabled == false)
        finderMenu.performActionForItem(at: finderMenu.indexOfItem(withTitle: "Open in New Window"))
        precondition(windows.last == PhotoSelection(finder.url) && model.photo == finder.url && model.needsFolderAccess)
        model.beginEditing()
        checkFileActions(enabled: false)
        finderMenu.performActionForItem(at: finderMenu.indexOfItem(withTitle: "Open in New Window"))
        precondition(windows.count == 5, "A pinned command must not act while editing")
        rotateMenu.update()
        precondition(rotateMenu.items.allSatisfy { !$0.isEnabled })
        precondition(actions.snapshot() == nil)
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy { !$0.isEnabled }, "Editing must disable file actions")
        model.cancelEditing()
        model.backToLibrary()
        model.changeLibraryView(.allPhotos)
        try await PhotoActions.reveal(finder) { precondition($0 == finder.url) }
        try await PhotoActions.reveal(grid) { precondition($0 == selected) }
        try fm.removeItem(at: external)
        try await checkClipboard(actions, otherWindow: Workspace(library: library), grid: grid, missing: finder)
        do {
            try await PhotoActions.reveal(finder) { _ in preconditionFailure("Revealed a missing file") }
            preconditionFailure("Missing file should report an error")
        } catch is CatalogError {}
        try await checkSharing(base)
        try await checkFrameActions(base)
        try await checkPrinting(base)
        try await checkOpenWith(base)
        try await checkBatchExport(base)
        try await checkPhotoDrag(base)
        try await checkFileOperations(base)
        try await checkRotation(base)
        try checkReplacedDraft(base, png: png)
        try await checkReplacedActions(base, png: png)
        try await checkRetry(base, png: png)
        try await checkFavoriteActions(base, png: png)
        try await checkAlbumActions(base, png: png)
        print("Photo action checks passed.")
    }

    static func checkShareAnchor(_ actions: PhotoActions) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 550),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let delegate = ShareToolbar(actions)
        defer { withExtendedLifetime(delegate) {} }
        let toolbar = NSToolbar(identifier: "SharePlacement")
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unified
        window.toolbar = toolbar
        guard let item = toolbar.items.last, let button = item.view as? NSPopUpButton,
              let menu = button.menu, let overflow = item.menuFormRepresentation?.submenu else {
            preconditionFailure("Share needs a toolbar button and an overflow menu")
        }
        precondition(button.image != nil && button.pullsDown)
        for commands in [menu, overflow] {
            let visible = commands.items.filter { !$0.isHidden }
            precondition(visible.map(\.title) == ["Share…", "Export Edited Copy…"])
            precondition(visible.allSatisfy { $0.action != nil && $0.target === actions })
        }
        for width: CGFloat in [660, 1100] {
            window.setContentSize(NSSize(width: width, height: 550))
            window.layoutIfNeeded()
            let anchor = actions.shareAnchor(in: window)
            precondition(anchor?.view === button && anchor?.rect == button.bounds && !button.bounds.isEmpty,
                         "The picker must follow the Share button as the window resizes")
        }
        window.toolbar = nil
        let fallback = actions.shareAnchor(in: window)
        precondition(fallback?.view === window.contentView, "A detached toolbar button cannot anchor sharing")
    }

    static func checkMenus(_ model: Workspace, selected: URL) {
        let actions = model.photoActions
        let grid = actions.contextMenu(for: selected)!
        grid.update()
        let commands = grid.items.filter { !$0.isSeparatorItem }
        precondition(commands.allSatisfy { $0.image != nil && $0.isEnabled })
        precondition(commands.map(\.title) == ["Open", "Open in New Window", "Open With", "Edit", "Show Info",
                                               "Add to Favorites", "Add to Album", "Rotate Left",
                                               "Rotate Right", "Copy Image", "Share…",
                                               "Export Edited Copy…", "Print…", "Rename…", "Reveal in Finder", "Move to Trash"])
        precondition(grid.items.filter(\.isSeparatorItem).count == 4)
        precondition(commands.allSatisfy {
            if $0.title == "Add to Album" { return $0.representedObject as? [URL] == [selected] }
            guard let photo = $0.representedObject as? PhotoActionTarget else { return false }
            return photo.url == selected && photo.edit.exposure == 0.5
        })
        precondition(commands.map(\.keyEquivalent) == ["\r", "\r", "", "e", "i", "f", "", "l", "l", "c", "", "e", "p", "", "r", "\u{8}"])
        precondition(grid.item(withTitle: "Open")?.keyEquivalentModifierMask == [])
        precondition(grid.item(withTitle: "Open in New Window")?.keyEquivalentModifierMask == .command)
        precondition(grid.item(withTitle: "Print…")?.keyEquivalentModifierMask == .command)
        precondition(grid.item(withTitle: "Add to Favorites")?.keyEquivalentModifierMask == [])
        precondition(grid.item(withTitle: "Rotate Left")?.keyEquivalentModifierMask == .command)
        precondition(grid.item(withTitle: "Rotate Right")?.keyEquivalentModifierMask == [.command, .shift])
        precondition(grid.item(withTitle: "Copy Image")?.keyEquivalentModifierMask == .command)
        precondition(grid.item(withTitle: "Reveal in Finder")?.keyEquivalentModifierMask == .command)
        precondition(model.photo == nil)
        model.selection = nil
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Open in New Window"))
        precondition(model.photo == nil && model.selection == nil)
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Rotate Left"))
        precondition(model.photo == nil && model.library.savedEdit(for: selected).geometry == [.rotateLeft])
        model.undo()
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Show Info"))
        precondition(model.photo == selected && model.isShowingInfo)
        let viewer = actions.contextMenu(for: selected)!
        precondition(viewer.item(withTitle: "Open") == nil)
        precondition(viewer.items.filter { !$0.isSeparatorItem }.count == 15)
        viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Open in New Window"))
        precondition(model.photo == selected && model.isShowingInfo)
        precondition(viewer.item(withTitle: "Open With")?.submenu != nil && viewer.item(withTitle: "Print…") != nil)
        viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Rotate Right"))
        precondition(model.edit.geometry == [.rotateRight] && model.isShowingInfo)
        model.undo()
        precondition(model.edit == PhotoEdit(exposure: 0.5) && !model.canUndo)
        viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Hide Info"))
        precondition(!model.isShowingInfo && model.photo == selected)
        model.backToLibrary()
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Edit"))
        precondition(model.photo == selected && model.isEditing && actions.contextMenu(for: selected) == nil)
        model.cancelEditing()
        model.backToLibrary()
    }

    static func checkFavoriteActions(_ base: URL, png: Data) async throws {
        let folder = base.appendingPathComponent("Favorites", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = Array("ABCDEFGHIJKL").map { folder.appendingPathComponent(String($0) + ".png") }
        for url in urls { try png.write(to: url) }
        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("favorites.sqlite"), watchChanges: false)
        library.addFolders([folder])
        let suite = "Focal.Favorites." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = Workspace(library: library, preferences: prefs)
        let actions = model.photoActions
        func settle() async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while library.isIndexing || actions.isChangingFavorites {
                precondition(ProcessInfo.processInfo.systemUptime < deadline, "Favorite action did not settle")
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        try await settle()
        model.setSort(.filename)
        var additions = [URL]()
        actions.didAddFavorite = { additions.append($0) }
        model.selection = urls[0]
        let menu = actions.contextMenu(for: urls[0])!
        model.selection = urls[1]
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Add to Favorites"))
        try await settle()
        precondition(library.isFavorite(urls[0]) && !library.isFavorite(urls[1]), "A context menu must pin its target")
        precondition(additions.isEmpty, "Do not bounce a different selection")
        actions.perform(.favorite)
        try await settle()
        precondition(additions == [urls[1]] && library.isFavorite(urls[1]))
        let selected = Array(urls.prefix(3))
        model.selectedPhotos = PhotoSelection(urls: selected)
        actions.perform(.favorite)
        try await settle()
        precondition(selected.allSatisfy(library.isFavorite), "Mixed selections add only missing favorites")
        let marked = actions.contextMenu(for: urls[0])!
        marked.update()
        precondition(marked.item(withTitle: "Remove from Favorites")?.isEnabled == true)
        model.chooseLibraryFolder(nil, favorites: true)
        precondition(model.libraryCount == 3 && model.libraryTitle == "Favorites")
        model.changeLibraryView(.months)
        let restored = Workspace(library: library, preferences: prefs)
        precondition(restored.favoritesOnly && restored.libraryView == .months && restored.libraryCount == 3)
        model.search("d.png", immediately: true)
        precondition(model.libraryCount == 0, "Search escaped Favorites")
        model.search("")
        model.showsFilmstrip = true
        model.openFromGrid(urls[1])
        let strip = await model.filmstripPage(offset: 0, limit: 16)
        precondition(strip.map(\.url) == selected && strip.allSatisfy(\.isFavorite))
        model.beginEditing()
        actions.perform(.favorite)
        precondition(!actions.isChangingFavorites && library.isFavorite(urls[1]))
        model.cancelEditing()
        for expected in [urls[2], urls[0], nil] {
            actions.perform(.favorite)
            try await settle()
            precondition(model.photo == expected, "Removing a favorite should advance, step back, then close")
        }
        precondition(model.libraryCount == 0 && model.favoritesOnly && model.selection == nil)
        model.chooseLibraryFolder(nil)
        precondition(model.libraryCount == urls.count && !model.favoritesOnly)
        model.selectedPhotos = PhotoSelection(urls: urls)
        actions.perform(.favorite)
        try await settle()
        let bulkMenu = actions.contextMenu(for: urls[0])!
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        repeat {
            try await Task.sleep(nanoseconds: 5_000_000)
            bulkMenu.update()
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "Favorite selection lookup did not finish")
        } while bulkMenu.item(withTitle: "Remove from Favorites") == nil
        model.selectedPhotos = PhotoSelection(urls: urls, primary: urls[3])
        let reanchored = actions.contextMenu(for: urls[3])!
        reanchored.update()
        precondition(reanchored.item(withTitle: "Remove from Favorites")?.isEnabled == true,
                     "Right-clicking within the same group must keep the resolved menu action")
        reanchored.performActionForItem(at: reanchored.indexOfItem(withTitle: "Remove from Favorites"))
        try await settle()
        precondition(!urls.contains(where: library.isFavorite))
        precondition(additions == [urls[1]], "Bulk saves and removals must not replay the feedback")
        model.selection = urls[0]
        model.openFromGrid(urls[0])
        actions.perform(.favorite)
        model.step(1)
        try await settle()
        precondition(library.isFavorite(urls[0]) && model.photo == urls[1] && additions == [urls[1]],
                     "A slow save must not bounce the next photo’s heart")
        actions.perform(.favorite)
        try await settle()
        precondition(additions == [urls[1], urls[1]], "The viewer must receive one event after saving")
        model.step(-1)
        actions.perform(.favorite)
        try await settle()
        precondition(!library.isFavorite(urls[0]) && additions.count == 2)
        // Remove the catalog entry before the queued write starts.
        model.backToLibrary()
        model.selection = urls[0]
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        model.window = window
        actions.perform(.favorite)
        library.removeFolder(library.folders[0].id)
        try await settle()
        guard let warning = window.attachedSheet else { preconditionFailure("Expected a missing favorite warning") }
        window.endSheet(warning)
        precondition(additions.count == 2, "A failed favorite must stay quiet")
        for url in urls { precondition((try? Data(contentsOf: url)) == png) }
    }

    static func checkRotation(_ base: URL) async throws {
        let url = base.appendingPathComponent("Odd dimensions.png").resolvingSymlinksInPath()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 13, pixelsHigh: 9, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        let original = bitmap.representation(using: .png, properties: [:])!
        try original.write(to: url)
        let db = base.appendingPathComponent("rotation.sqlite")
        let library = PhotoLibrary(databaseURL: db, watchChanges: false)
        let model = Workspace(library: library)
        var saved = PhotoEdit(geometry: [.flipHorizontal], exposure: 0.5, saturation: 0.7)
        saved.crop(to: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        try library.saveEdit(saved, for: url)
        model.openExternal(url)
        let revision = library.revision
        let pipeline = ImagePipeline()
        let stamp = Date()
        let before = try await pipeline.thumbnail(url: url, modified: stamp, edit: saved, pixels: 100)
        precondition(before.width == 6 && before.height == 9)
        model.photoActions.perform(.rotateLeft)
        var expected = saved
        expected.geometry.append(.rotateLeft)
        precondition(model.edit == expected && library.revision > revision && !model.isEditing)
        let after = try await pipeline.thumbnail(url: url, modified: stamp, edit: model.edit, pixels: 100)
        precondition(after.width == 9 && after.height == 6, "Retain the rounded crop edges after rotation")
        let reopened = PhotoLibrary(databaseURL: db, watchChanges: false)
        precondition(reopened.savedEdit(for: url) == expected)
        model.beginEditing()
        model.beginCrop()
        precondition(model.crop?.rect == CGRect(x: 0, y: 0, width: 1, height: 0.5))
        precondition(model.pendingEdit == expected && !model.canUndo)
        var flipped = model.crop!
        flipped.transform(.flipHorizontal)
        let size = CGSize(width: 13, height: 9)
        precondition(flipped.result.outputSize(for: size) == CGSize(width: 9, height: 6))
        let reopenedCrop = CropDraft(flipped.result)
        precondition(reopenedCrop.rect == flipped.rect && reopenedCrop.result == flipped.result)
        precondition(reopenedCrop.base.outputSize(for: size) == CGSize(width: 9, height: 13))
        model.moveCrop(to: CropDraft.full)
        precondition(model.pendingEdit.geometry == [.flipHorizontal, .rotateLeft])
        model.cancelEditing()
        precondition(model.edit == expected && model.canUndo)
        for _ in 0..<3 { model.photoActions.perform(.rotateLeft) }
        precondition(model.edit == saved, "A full turn must restore the original recipe")
        for _ in 0..<4 { model.undo() }
        precondition(!model.canUndo && model.edit == saved)
        model.photoActions.perform(.rotateRight)
        model.beginEditing()
        var adjusted = model.edit
        adjusted.contrast = 1.2
        model.updateEdit(adjusted)
        precondition(model.commit() && !model.canUndo, "Undo must not roll back newer saved edits")
        model.photoActions.perform(.rotateLeft)
        model.revert()
        precondition(!model.canUndo && model.edit == PhotoEdit())
        precondition((try? Data(contentsOf: url)) == original)
    }

    static func checkReplacedDraft(_ base: URL, png: Data) throws {
        let fm = FileManager.default
        let url = base.appendingPathComponent("Draft.png").resolvingSymlinksInPath()
        let previous = base.appendingPathComponent("Previous draft.png")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        func createFile() throws {
            try png.write(to: url)
            try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        }
        try createFile()
        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("draft.sqlite"), watchChanges: false)
        let model = Workspace(library: library)
        let saved = PhotoEdit(exposure: 0.25)
        try library.saveEdit(saved, for: url)
        model.openExternal(url)
        let target = model.photoActions.snapshot()!
        model.beginEditing()
        model.updateEdit(PhotoEdit(exposure: 0.5))
        model.beginCrop()
        model.moveCrop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let pending = model.pendingEdit
        try fm.moveItem(at: url, to: previous)
        do {
            try library.saveEdit(pending, for: url)
            preconditionFailure("Saved a recipe for a missing file")
        } catch ImagePipeline.Failure.unreadable {}
        try createFile()
        let visit = model.photoVisit
        model.retryViewing(url, visit: visit)
        precondition(model.photoVisit == visit && model.isCropping && model.pendingEdit == pending)
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        model.window = window
        precondition(!model.commit() && model.isEditing && model.isCropping && model.pendingEdit == pending)
        guard let warning = window.attachedSheet else { preconditionFailure("Expected a changed-file warning") }
        window.endSheet(warning)
        precondition(library.savedEdit(for: url) == PhotoEdit(), "A draft followed a same-date replacement")
        do {
            _ = try PhotoFileSnapshot(target)
            preconditionFailure("A stale file action retargeted the replacement")
        } catch ImagePipeline.Failure.sourceChanged {}
        try fm.removeItem(at: url)
        try fm.moveItem(at: previous, to: url)
        precondition(library.savedEdit(for: url) == saved && model.commit() && library.savedEdit(for: url) == pending)
    }

    static func checkReplacedActions(_ base: URL, png: Data) async throws {
        let fm = FileManager.default
        let url = base.appendingPathComponent("Delayed.png").resolvingSymlinksInPath()
        let destination = base.appendingPathComponent("Delivery", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("delayed.sqlite"), watchChanges: false)
        let model = Workspace(library: library)
        let actions = model.photoActions
        let missing = PhotoActionTarget(url: url, edit: PhotoEdit())
        try png.write(to: url)
        model.openExternal(url)
        let original = actions.snapshot()!
        let edited = PhotoActionTarget(url: url, edit: PhotoEdit(exposure: 0.5))
        let providers = [original, edited].map(PhotoShare.provider(for:))
        try fm.moveItem(at: url, to: base.appendingPathComponent("Old.png"))
        try png.write(to: url)
        let current = actions.snapshot()!
        precondition(current.source == original.source && current.source != ImageSourceVersion(url))
        precondition(model.dragPhoto(url) == nil, "A stale viewer must not start a drag")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("untouched", forType: .string)
        do {
            try await actions.startCopy(current, to: board).value
            preconditionFailure("Copied a replacement")
        } catch ImagePipeline.Failure.sourceChanged {}
        precondition(board.string(forType: .string) == "untouched")
        for provider in providers {
            do {
                _ = try await sharedBytes(provider)
                preconditionFailure("Shared a replacement")
            } catch {}
        }
        do {
            _ = try await PhotoPrinting.operation(for: edited)
            preconditionFailure("Printed a replacement")
        } catch ImagePipeline.Failure.sourceChanged {}
        do {
            try await PhotoActions.reveal(original) { _ in preconditionFailure("Revealed a replacement") }
        } catch ImagePipeline.Failure.sourceChanged {}
        let copy = destination.appendingPathComponent("Copy.png")
        let open = PhotoOpenWith(model: model, chooseDestination: { _ in copy },
                                 launch: { _, _ in preconditionFailure("Opened a replacement") })
        for asCopy in [false, true] {
            do {
                try await open.open(edited, in: base, editedCopy: asCopy)
                preconditionFailure("Open With accepted a replacement")
            } catch ImagePipeline.Failure.sourceChanged {}
        }
        let report = await BatchExport.run([missing, edited], to: destination, format: .png, options: ExportOptions())
        precondition(report.failed == 2 && report.saved == 0)
        precondition((try? fm.contentsOfDirectory(atPath: destination.path)) == [])
        model.openExternal(url)
        try model.photoActions.snapshot()!.validateSource()
    }

    static func checkRetry(_ base: URL, png: Data) async throws {
        let url = base.appendingPathComponent("Retry.png").resolvingSymlinksInPath()
        try Data("Incomplete".utf8).write(to: url)
        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("retry.sqlite"), watchChanges: false)
        let model = Workspace(library: library)
        let pipeline = ImagePipeline.shared
        precondition(model.openExternal([url]))
        let failedVisit = model.photoVisit
        let failed = model.photoActions.snapshot()!
        let initial = try? await pipeline.displayPreview(url: url, edit: failed.edit, pixels: 128, source: failed.source)
        precondition(initial == nil)
        try png.write(to: url, options: .atomic)
        let saved = PhotoEdit(exposure: 0.25)
        try library.saveEdit(saved, for: url)
        do {
            _ = try await pipeline.displayPreview(url: url, edit: failed.edit, pixels: 128, source: failed.source)
            preconditionFailure("A preview silently switched to a replacement during the original visit")
        } catch ImagePipeline.Failure.sourceChanged {}
        model.retryViewing(url, visit: failedVisit)
        let fresh = model.photoActions.snapshot()!
        precondition(fresh.source != failed.source && fresh.edit == saved && model.needsFolderAccess)
        let preview = try await pipeline.displayPreview(url: url, edit: fresh.edit, pixels: 128, source: fresh.source)
        precondition(preview.image.width == 1)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try await model.photoActions.startCopy(fresh, to: board).value
        precondition(board.data(forType: .png) != nil)
        model.beginEditing(target: fresh)
        precondition(model.isEditing && model.edit == saved)
        model.cancelEditing()
    }

    static func checkClipboard(_ actions: PhotoActions, otherWindow: Workspace,
                               grid: PhotoActionTarget, missing: PhotoActionTarget) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep this", forType: .string)
        do {
            try await actions.startCopy(missing, to: board).value
            preconditionFailure("Copied a missing image")
        } catch ImagePipeline.Failure.unreadable {}
        precondition(board.string(forType: .string) == "keep this")

        otherWindow.selection = grid.url
        let superseded = actions.startCopy(grid, to: board)
        let latest = otherWindow.photoActions.startCopy(grid, to: board)
        do {
            try await superseded.value
            preconditionFailure("Obsolete copy succeeded")
        } catch is CancellationError {}
        try await latest.value
        precondition(otherWindow.actionNotice == "Image copied")
        precondition(board.data(forType: .png).flatMap(NSImage.init(data:)) != nil)

        otherWindow.showNotice("Album updated")
        let slow = otherWindow.photoActions.startCopy(grid, to: board)
        board.clearContents()
        board.setString("newer content", forType: .string)
        try await slow.value
        precondition(board.string(forType: .string) == "newer content")
        precondition(otherWindow.actionNotice == "Album updated")

        let moving = otherWindow.photoActions.startCopy(grid, to: board)
        otherWindow.selection = nil
        try await moving.value
        precondition(otherWindow.actionNotice == "Copied \(grid.url.lastPathComponent)")
        otherWindow.openInNewWindow = { _ in }  // Detached real window, not a headless workspace.
        otherWindow.selection = grid.url
        try await otherWindow.photoActions.startCopy(grid, to: board).value
        precondition(otherWindow.actionNotice == "Copied \(grid.url.lastPathComponent)")
    }
}
