import AppKit

/// Run the actual window controllers against a private catalog. All files,
/// including exported copies, live under the temporary fixture directory.
@main @MainActor
enum WindowChecks {
    static func main() async throws {
        let app = NSApplication.shared
        let name = "Focal.Windows." + UUID().uuidString
        let preferences = UserDefaults(suiteName: name)!
        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(name, isDirectory: true)
        defer {
            preferences.removePersistentDomain(forName: name)
            try? files.removeItem(at: base)
        }
        let camera = base.appendingPathComponent("Camera", isDirectory: true)
        let phone = base.appendingPathComponent("Phone", isDirectory: true)
        for folder in [camera, phone] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
        let first = camera.appendingPathComponent("Trip 2.png")
        let second = camera.appendingPathComponent("Trip 10.png")
        let other = phone.appendingPathComponent("Phone.png")
        let external = base.appendingPathComponent("Temporary.png")
        for url in [first, second, other, external] { try image.write(to: url) }

        let library = PhotoLibrary(databaseURL: base.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
        library.addFolders([camera, phone])
        let deadline = Date().addingTimeInterval(5)
        while library.isIndexing && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let folder = library.folders.first { $0.url == camera }!.id
        let phoneFolder = library.folders.first { $0.url == phone }!.id
        let album = try await library.createAlbum(named: "Album", photos: [first, other])
        let owner = WindowCoordinator(library: library, preferences: preferences)
        owner.commands.install()
        defer {
            for controller in owner.windows { controller.close() }
            app.windowsMenu = nil
            app.mainMenu = nil
        }
        let file = app.mainMenu!.item(withTitle: "File")!.submenu!
        let view = app.mainMenu!.item(withTitle: "View")!.submenu!
        func perform(_ command: String, in menu: NSMenu) {
            menu.update()
            let index = menu.indexOfItem(withTitle: command)
            precondition(index >= 0 && menu.items[index].isEnabled, "Missing or disabled command: \(command)")
            menu.performActionForItem(at: index)
        }
        perform("New Window", in: file)
        let left = owner.active!
        // Start a real rename sheet, attempt close and quit, then cancel.
        left.model.fileOperations.rename(PhotoActionTarget(url: first, edit: PhotoEdit()))
        let window = left.window!
        let timeout = ContinuousClock.now + .seconds(5)
        while window.attachedSheet == nil && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let sheet = window.attachedSheet else { preconditionFailure("Missing rename sheet") }
        precondition(!left.windowShouldClose(window) && !owner.canQuit())
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        while left.model.fileOperations.isBusy && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(left.windowShouldClose(window) && files.fileExists(atPath: first.path))
        checkLibraryTransition(in: window)
        try await checkLibraryTitle(in: window)
        let transition = PhotoTransition()
        transition.change(from: nil, to: first, in: window, fromGrid: true, background: .black,
                          bottomInset: 0, enlargeSmallPhotos: false)
        let pixel = 1 / window.backingScaleFactor
        precondition(transition.posterLimit == CGSize(width: pixel, height: pixel),
                     "The opening preview should use the photo's catalog dimensions at actual size")
        transition.change(from: nil, to: first, in: window, fromGrid: true, background: .black,
                          bottomInset: 0, enlargeSmallPhotos: true)
        precondition(transition.posterLimit == nil)
        transition.cancel()

        // The standalone checks don't track the main menu. Supply the item
        // AppKit normally adds the first time the View menu opens.
        let toggle = #selector(NSWindow.toggleFullScreen(_:))
        let fullScreen = NSMenuItem(title: "Enter Full Screen", action: toggle, keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = .function
        view.addItem(fullScreen)
        func checkFullScreenItem() {
            let matches = view.items.filter { $0.action == toggle }
            precondition(matches.count == 1 && matches.first === fullScreen,
                         "The View menu must retain exactly one native full-screen command")
        }
        checkFullScreenItem()
        left.model.chooseLibraryFolder(folder)
        left.model.setSort(.filename)
        left.model.changeLibraryView(.months)
        left.model.search("Trip", immediately: true)
        left.model.selection = first
        precondition(file.item(withTitle: "New Window")?.keyEquivalentModifierMask == [.command, .option])
        precondition(file.item(withTitle: "New Album…")?.keyEquivalentModifierMask == .command)
        perform("New Window", in: file)
        let right = owner.active!
        checkFullScreenItem()
        precondition(owner.windows.count == 2 && right !== left && right.model !== left.model)
        precondition(right.window?.frame.origin != left.window?.frame.origin)
        precondition(right.model.library === library && right.model.hostWindow === right.window)
        precondition(right.model.folder == folder && right.model.selection == nil && right.model.searchText.isEmpty)
        right.model.chooseLibraryFolder(phoneFolder)
        right.model.setSort(.fileSize)
        right.model.openFromGrid(other)
        right.model.zoom = .actual
        right.model.viewerBackground = .black
        precondition(left.model.folder == folder && left.model.libraryCount == 2 && left.model.selection == first)
        precondition(left.model.sort == .filename && left.model.viewerBackground == .black && left.model.zoom == .fit)
        precondition(left.model.searchText == "Trip")
        // Route native commands through the active window, including its nested menus.
        left.windowDidBecomeMain(Notification(name: NSWindow.didBecomeMainNotification))
        checkFullScreenItem()
        precondition(file.item(withTitle: "Open in New Window")?.target === left.model.photoActions)
        precondition(view.item(withTitle: "Sort By")?.submenu?.items.first?.target === left.libraryControls)
        perform("Open in New Window", in: file)
        let opened = owner.active!
        precondition(opened.model.photo == first && opened.model.query == left.model.query)
        if #available(macOS 26, *) {
            opened.present()
            precondition(opened.window!.titlebarAppearsTransparent, "Fit should share the window background")
            opened.model.photoUnderToolbar = true
            opened.present()
            precondition(!opened.window!.titlebarAppearsTransparent, "The toolbar must protect the title over a photo")
        }
        perform("Next Photo", in: view)
        precondition(opened.model.photo == second && left.model.photo == nil && right.model.photo == other)
        if #available(macOS 26, *) {
            opened.present()
            precondition(opened.window!.titlebarAppearsTransparent && !window.titlebarAppearsTransparent)
        }
        precondition(right.model.zoom == .actual && left.model.selection == first)
        opened.close()
        left.model.selectedPhotos = PhotoSelection(urls: [first, second], primary: second)
        left.model.openInNewWindow?(.photos(left.model.selectedPhotos))
        precondition(owner.active?.model.photo == second && owner.active?.model.position == 1)
        owner.active?.model.step(-1)
        precondition(owner.active?.model.photo == first && left.model.selection == second)
        owner.active?.close()
        left.model.openInNewWindow?(.album(album.id))
        precondition(owner.active?.model.album == album.id && owner.active?.model.libraryCount == 2)
        owner.active?.close()
        left.model.openInNewWindow?(.favorites)
        precondition(owner.active?.model.favoritesOnly == true && !left.model.favoritesOnly)
        owner.active?.close()
        left.model.openInNewWindow?(.folder(phoneFolder))
        precondition(owner.active?.model.folder == phoneFolder && left.model.folder == folder)
        owner.active?.close()

        // A new Finder request must not replace a live draft in another window.
        right.present()
        owner.didActivate(right)
        right.model.beginEditing()
        right.model.updateEdit(PhotoEdit(exposure: 0.25))
        right.present()

        // AppKit synchronizes toolbars that share an identifier. A new
        // library window must leave the draft's Done and Cancel controls intact.
        let editorToolbar = right.window!.toolbar!
        let editorItems = editorToolbar.items.map(\.itemIdentifier.rawValue)
        precondition(editorItems.contains("cancel") && editorItems.contains("done"))
        perform("New Window", in: file)
        let extra = owner.active!
        let libraryToolbar = extra.window!.toolbar!
        precondition(libraryToolbar.identifier != editorToolbar.identifier)
        precondition(libraryToolbar.items.contains { $0.itemIdentifier.rawValue == "libraryView" })
        precondition(editorToolbar.items.map(\.itemIdentifier.rawValue) == editorItems)
        extra.close()
        precondition(editorToolbar.isVisible && editorToolbar.items.map(\.itemIdentifier.rawValue) == editorItems)
        owner.didActivate(right)

        precondition(owner.openExternal([external, second]))
        let finder = owner.active!
        precondition(finder !== right && right.model.isEditing && right.model.pendingEdit.exposure == 0.25)
        precondition(finder.model.total == 2 && finder.model.photo == external)
        let narrow = finder.window!
        narrow.setFrame(NSRect(origin: narrow.frame.origin, size: narrow.minSize), display: true)
        finder.model.didDisplay(external)
        finder.present()
        guard let favorite = finder.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "favorite" }),
              let overflow = favorite.menuFormRepresentation else { preconditionFailure("Missing favorite overflow item") }
        precondition(overflow.view == nil && !overflow.isEnabled && !favorite.isEnabled)
        finder.model.step(1)
        finder.model.didDisplay(second)
        finder.present()
        precondition(overflow.isEnabled && overflow.title == "Add to Favorites" && overflow.image != nil)
        let menu = NSMenu()
        menu.addItem(overflow.copy() as! NSMenuItem)
        perform("Add to Favorites", in: menu)
        let favoriteDeadline = ContinuousClock.now + .seconds(5)
        while finder.model.photoActions.isChangingFavorites && ContinuousClock.now < favoriteDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        finder.present()
        precondition(library.isFavorite(second) && overflow.title == "Remove from Favorites" && overflow.image != nil)
        finder.model.openInNewWindow?(.photos(PhotoSelection(second)))
        let clone = owner.active!
        finder.close()
        clone.model.step(-1)
        precondition(clone.model.photo == external && !clone.model.accessForAction(at: external).isEmpty)
        let count = owner.windows.count
        precondition(owner.openExternal([external]) && owner.windows.count == count && owner.active === clone)
        clone.close()
        try await checkIdleMaintenance(owner: owner, grid: left.model, editor: right.model, base: base)
        right.close()
        precondition(owner.windows.count == 1 && owner.active === left && left.model.selection == second)
        left.close()
        precondition(owner.windows.isEmpty && file.item(withTitle: "Open in New Window") == nil)
        try await checkMenuBar(owner: owner, first: first, second: second)
        perform("New Window", in: file)
        precondition(owner.windows.count == 1 && owner.active?.model.photo == nil)
        let reopened = owner.active!.model
        checkFullScreenItem()
        precondition(reopened.folder == folder && reopened.sort == .filename)
        precondition(reopened.libraryView == .months && reopened.searchInput.isEmpty)
        let peer = owner.newWindow()
        peer.model.chooseLibraryFolder(phoneFolder)
        peer.model.setSort(.fileSize)
        owner.didActivate(owner.windows.first!)
        precondition(owner.canQuit())
        let resumed = Workspace(library: library, preferences: preferences)
        precondition(resumed.folder == folder && resumed.sort == .filename && resumed.libraryView == .months)
        try await checkMediaWindow(owner: owner, base: base)
        try await checkExportShutdown(owner: owner, base: base, photo: first)
        print("Window creation, menu routing, folder isolation, photo sets, Finder grants, drafts and close/reopen passed.")
    }

    private static func checkIdleMaintenance(owner: WindowCoordinator, grid: Workspace, editor: Workspace,
                                             base: URL) async throws {
        let library = grid.library
        let db = try LibraryDatabase(path: base.appendingPathComponent("Catalog.sqlite").path, createSchema: false)
        try db.exec("""
            CREATE TABLE disposable(data BLOB);
            INSERT INTO disposable VALUES(zeroblob(34 * 1024 * 1024));
            DROP TABLE disposable;
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
        func freePages() -> Int {
            guard let row = try? db.query("PRAGMA freelist_count"), (try? row.step()) == true else {
                preconditionFailure("Couldn’t measure free pages")
            }
            return row.integer(0)
        }

        let selection = grid.selectedPhotos
        let current = editor.photo!
        let before = freePages()
        precondition(before > 0 && editor.isEditing)
        defer { owner.cancelMaintenance() }
        owner.scheduleMaintenance(after: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(150))
        precondition(freePages() == before, "A draft in another window should block compaction")
        editor.cancelEditing()

        let reserved = try library.beginExporting([current])
        owner.scheduleMaintenance(after: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(150))
        library.endExporting(reserved)
        precondition(freePages() == before, "An export should block compaction")

        owner.scheduleMaintenance(after: .milliseconds(30))
        precondition(owner.requestTermination { _ in } == .terminateNow)
        try await Task.sleep(for: .milliseconds(150))
        precondition(freePages() == before, "Quitting should cancel the pending deadline")

        library.startMaintenanceIfIdle()
        precondition(owner.openExternal([current]))
        try await Task.sleep(for: .milliseconds(150))
        precondition(freePages() == before, "Finder should interrupt the maintenance worker")

        let revision = library.revision
        owner.scheduleMaintenance(after: .milliseconds(100))
        let deadline = ContinuousClock.now + .seconds(5)
        while revision == library.revision && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(freePages() == 0, "Idle maintenance failed to reclaim the catalog")
        precondition(library.revision == revision + 1 && library.statusMessage == nil)
        precondition(grid.selectedPhotos == selection && editor.photo == current)
        precondition(library.urls(in: grid.query, at: IndexSet(integersIn: 0..<selection.count)) == selection.urls)
        print("Idle cleanup respected drafts, exports and Finder requests across windows.")
    }

    private static func checkExportShutdown(owner: WindowCoordinator, base: URL, photo: URL) async throws {
        let destination = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let targets = try (0..<48).map { index -> PhotoActionTarget in
            let url = base.appendingPathComponent("Export-\(index).png")
            try FileManager.default.copyItem(at: photo, to: url)
            return PhotoActionTarget(url: url, edit: PhotoEdit())
        }
        let left = owner.newWindow()
        let right = owner.newWindow()
        let one = try await left.model.startBatch(targets, to: destination, format: .png, options: ExportOptions())
        let two = try await right.model.startBatch(targets, to: destination, format: .png, options: ExportOptions())
        var decision: Bool?
        let result = owner.requestTermination { decision = $0 }
        guard result == .terminateLater, let window = right.window, let question = window.attachedSheet else {
            preconditionFailure("Quit must ask once about both exports")
        }
        precondition(left.window?.attachedSheet == nil)
        window.endSheet(question, returnCode: .alertSecondButtonReturn)
        let deadline = ContinuousClock.now + .seconds(5)
        while decision == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        precondition(decision == true && !left.model.isExporting && !right.model.isExporting)
        let first = await one.value
        let second = await two.value
        precondition((try? FileManager.default.contentsOfDirectory(atPath: destination.path).count) == first.saved + second.saved)

        // Completion while the close question is open must not cause another
        // prompt or close the window after choosing Keep Exporting.
        let short = try await right.model.startBatch([targets[0]], to: destination, format: .png, options: ExportOptions())
        precondition(!right.windowShouldClose(window))
        guard let sheet = window.attachedSheet else { preconditionFailure("Missing stop export sheet") }
        let report = await short.value
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(100))
        precondition(window.isVisible && window.attachedSheet == nil && report.saved == 1)
    }

    private static func checkLibraryTitle(in window: NSWindow) async throws {
        let toolbar = window.toolbar!
        let original = window.frame
        let tabs = toolbar.items.first { $0.itemIdentifier.rawValue == "libraryView" }!.view!
        precondition(window.title == "All Photos" && window.subtitle == "3 items")
        if #available(macOS 27, *) {
            // The native title triggers AppKit's scroll edge, even in wide windows.
            for size in [original.size, window.minSize, original.size] {
                window.setFrame(NSRect(origin: original.origin, size: size), display: true)
                try await Task.sleep(for: .milliseconds(20))
                precondition(window.titleVisibility == .visible && !window.titlebarAppearsTransparent)
                precondition(!toolbar.items.contains { $0 is LibraryTitleItem })
                precondition(toolbar.items.contains { $0.view === tabs })
                precondition(window.subtitle == "3 items")
            }
            return
        }
        guard let title = toolbar.items.first(where: { $0 is LibraryTitleItem }) as? LibraryTitleItem,
              let view = title.view else { preconditionFailure("Missing library title") }
        let midpoint = tabs.convert(tabs.bounds, to: nil).midX
        let width = view.frame.width
        precondition(width > 0)
        for selection in [9, 10, 999, 1000] {
            let counts = LibrarySubtitle(total: 1000, unit: "items", selected: selection, suffix: " · PNG")
            title.update(title: window.title, counts: counts, width: width)
            try await Task.sleep(for: .milliseconds(20))
            precondition(view.frame.width == width && tabs.convert(tabs.bounds, to: nil).midX == midpoint)
            precondition(title.toolTip?.hasSuffix(counts.text) == true)
        }
        // Fall back to the native title at minimum width without replacing the tabs.
        for frame in [NSRect(origin: original.origin, size: window.minSize), original] {
            window.setFrame(frame, display: true)
            let compact = frame.width == window.minSize.width
            let deadline = ContinuousClock.now + .seconds(2)
            while window.titleVisibility != (compact ? .visible : .hidden) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(toolbar.items.contains { $0 is LibraryTitleItem } == !compact)
            precondition(toolbar.items.contains { $0.view === tabs })
            precondition(window.subtitle == "3 items")
        }
    }

    private static func checkLibraryTransition(in window: NSWindow) {
        let split = window.contentViewController as! NSSplitViewController
        let pane = split.splitViewItems.last!.viewController.view
        let layer = pane.layer!
        let transition = LibraryTransition()
        transition.host = pane
        func startScale() -> CGFloat? {
            let zoom = layer.animation(forKey: "libraryZoom") as? CABasicAnimation
            return (zoom?.fromValue as? CATransform3D)?.m11
        }

        // Interrupt each animation before the next display frame.
        transition.change(from: .years, to: .months, reduced: false)
        precondition((startScale() ?? 1) < 1)
        transition.change(from: .allPhotos, to: .years, reduced: false)
        precondition((startScale() ?? 1) > 1)
        transition.change(from: .years, to: .years, reduced: false)
        precondition(startScale() == nil && (layer.animation(forKey: kCATransition) as? CATransition)?.type == .fade)
        transition.change(from: .years, to: .allPhotos, reduced: true)
        precondition(startScale() == nil && layer.animation(forKey: kCATransition) == nil)
    }
}
