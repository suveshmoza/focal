import AppKit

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
        actions.updateSharing(in: sharingMenu, target: actions.snapshot())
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
        actions.updateSharing(in: sharingMenu, target: actions.snapshot())
        sharingMenu.update()
        precondition(sharingMenu.items.allSatisfy(\.isEnabled), "A grid photo should allow sharing and export")
        precondition(sharingMenu.items.last?.keyEquivalent == "e" && sharingMenu.items.last?.keyEquivalentModifierMask == [.shift, .command])
        model.changeLibraryView(.months)
        precondition(actions.snapshot() == nil, "Hidden grid selection must not receive actions")
        model.openExternal(external)
        let finder = actions.snapshot()!
        precondition(finder.url == external.resolvingSymlinksInPath() && model.needsFolderAccess)
        model.beginEditing()
        precondition(actions.snapshot() == nil)
        actions.updateSharing(in: sharingMenu, target: actions.snapshot())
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
        print("Photo action checks passed.")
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
