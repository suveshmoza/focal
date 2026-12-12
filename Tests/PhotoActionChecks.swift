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
        precondition(grid.url == selected && grid.edit.exposure == 0.5)
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy(\.isEnabled), "A grid photo should allow sharing and export")
        precondition(sharingMenu.items.last?.keyEquivalent == "e" && sharingMenu.items.last?.keyEquivalentModifierMask == [.shift, .command])
        checkMenus(model, selected: selected)
        let second = root.appendingPathComponent("Second.png").resolvingSymlinksInPath()
        try png.write(to: second)
        let group = PhotoSelection(urls: [selected, second], primary: second)
        model.selectedPhotos = group
        precondition(actions.snapshot() == nil && actions.hasSelection)
        let menu = actions.contextMenu(for: second)!
        menu.update()
        precondition(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                     == ["Open", "Share…", "Reveal in Finder", "Move to Trash"])
        precondition(menu.item(withTitle: "Move to Trash")?.keyEquivalentModifierMask == .command)
        sharingMenu.update()
        precondition(sharingMenu.items[0].isEnabled && !sharingMenu.items[1].isEnabled)
        let batch = try await actions.targets(for: group, access: model.accessForAction(at: selected))
        model.selection = selected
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
        precondition(actions.contextMenu(for: selected) == nil)
        precondition(actions.snapshot() == nil, "Hidden grid selection must not receive actions")
        model.openExternal(external)
        checkShareAnchor(actions)
        let finder = actions.snapshot()!
        precondition(finder.url == external.resolvingSymlinksInPath() && model.needsFolderAccess)
        model.beginEditing()
        precondition(actions.snapshot() == nil)
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy { !$0.isEnabled }, "Editing must disable file actions")
        model.cancelEditing()
        model.backToLibrary()
        model.changeLibraryView(.allPhotos)
        try await PhotoActions.reveal(finder) { precondition($0 == finder.url) }
        try await PhotoActions.reveal(grid) { precondition($0 == selected) }
        try fm.removeItem(at: external)
        try await checkClipboard(actions, grid: grid, missing: finder)
        do {
            try await PhotoActions.reveal(finder) { _ in preconditionFailure("Revealed a missing file") }
            preconditionFailure("Missing file should report an error")
        } catch is CatalogError {}
        try await checkSharing(base)
        try await checkFileOperations(base)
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
        precondition(commands.count == 9 && commands.allSatisfy { $0.image != nil && $0.isEnabled })
        precondition(commands.map(\.title) == ["Open", "Edit", "Show Info", "Copy Image", "Share…",
                                               "Export Edited Copy…", "Rename…", "Reveal in Finder", "Move to Trash"])
        precondition(grid.items.filter(\.isSeparatorItem).count == 3)
        precondition(commands.allSatisfy {
            guard let photo = $0.representedObject as? PhotoActionTarget else { return false }
            return photo.url == selected && photo.edit.exposure == 0.5
        })
        precondition(commands.map(\.keyEquivalent) == ["\r", "e", "i", "c", "", "e", "", "r", "\u{8}"])
        precondition(grid.item(withTitle: "Copy Image")?.keyEquivalentModifierMask == .command)
        precondition(grid.item(withTitle: "Reveal in Finder")?.keyEquivalentModifierMask == .command)
        precondition(model.photo == nil)
        model.selection = nil
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Show Info"))
        precondition(model.photo == selected && model.isShowingInfo)
        let viewer = actions.contextMenu(for: selected)!
        precondition(viewer.item(withTitle: "Open") == nil)
        precondition(viewer.items.filter { !$0.isSeparatorItem }.count == 8)
        viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Hide Info"))
        precondition(!model.isShowingInfo && model.photo == selected)
        model.backToLibrary()
        grid.performActionForItem(at: grid.indexOfItem(withTitle: "Edit"))
        precondition(model.photo == selected && model.isEditing && actions.contextMenu(for: selected) == nil)
        model.cancelEditing()
        model.backToLibrary()
    }

    static func checkClipboard(_ actions: PhotoActions, grid: PhotoActionTarget, missing: PhotoActionTarget) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep this", forType: .string)
        do {
            try await actions.startCopy(missing, to: board).value
            preconditionFailure("Copied a missing image")
        } catch ImagePipeline.Failure.unreadable {}
        precondition(board.string(forType: .string) == "keep this")

        let superseded = actions.startCopy(grid, to: board)
        let latest = actions.startCopy(grid, to: board)
        do {
            try await superseded.value
            preconditionFailure("Obsolete copy succeeded")
        } catch is CancellationError {}
        try await latest.value
        precondition(board.data(forType: .png).flatMap(NSImage.init(data:)) != nil)

        let slow = actions.startCopy(grid, to: board)
        board.clearContents()
        board.setString("newer content", forType: .string)
        try await slow.value
        precondition(board.string(forType: .string) == "newer content")
    }
}
