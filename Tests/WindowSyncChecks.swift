import AppKit

@MainActor
func checkWindowSync() async throws {
    let fm = FileManager.default
    let name = "Focal.WindowSync." + UUID().uuidString
    let preferences = UserDefaults(suiteName: name)!
    let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(name, isDirectory: true)
    let root = base.appendingPathComponent("Camera", isDirectory: true)
    let other = base.appendingPathComponent("Phone", isDirectory: true)
    defer {
        preferences.removePersistentDomain(forName: name)
        try? fm.removeItem(at: base)
    }
    for folder in [root, other] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    let a = root.appendingPathComponent("A.png")
    let b = root.appendingPathComponent("B.png")
    let c = other.appendingPathComponent("C.png")
    let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
    for url in [a, b, c] { try data.write(to: url) }
    let library = PhotoLibrary(databaseURL: base.appendingPathComponent("catalog.sqlite"), watchChanges: false)
    library.addFolders([root, other])
    func settle(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < end else { throw CatalogError(message: "Window synchronization timed out.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    try await settle { !library.isIndexing }
    let folder = library.folders.first { $0.url == root }!.id
    let left = Workspace(library: library, preferences: preferences)
    let right = Workspace(library: library, preferences: preferences)
    let grid = Workspace(library: library, preferences: preferences)
    // Independent windows may export the same original. Only pending readers
    // prevent moving it, and unrelated photos stay available.
    let reader = try library.beginExporting([a, b])
    let secondReader = try library.beginExporting([a])
    library.finishedExporting(a, in: reader)
    do {
        _ = try library.beginMoving([a])
        preconditionFailure("Moving a photo out from under the other export")
    } catch is CatalogError {}
    library.endExporting(secondReader)
    let moving = try library.beginMoving([a, c])
    do {
        _ = try library.beginExporting([c])
        preconditionFailure("Exporting a photo that is moving")
    } catch is CatalogError {}
    library.endMoving(moving)
    library.endExporting(reader)
    library.endMoving(try library.beginMoving([a, b, c]))
    grid.chooseLibraryFolder(library.folders.first { $0.url == other }!.id)
    grid.search("C", immediately: true)
    grid.selection = c
    left.setSort(.filename)
    left.chooseLibraryFolder(folder)
    left.openFromGrid(a)
    right.openExternal([a, b])
    right.zoom = .actual
    left.beginEditing()
    let warm = PhotoEdit(exposure: 0.5)
    let cool = PhotoEdit(exposure: -0.25)
    left.updateEdit(warm)
    precondition(right.edit == PhotoEdit() && left.commit() && right.edit == warm && right.zoom == .actual)
    left.beginEditing()
    right.beginEditing()
    left.updateEdit(cool)
    right.updateEdit(PhotoEdit(exposure: 0.75))
    precondition((try? library.beginMoving([a, b])) == nil, "A live draft must block destructive file operations")
    precondition(left.commit() && right.edit.exposure == 0.75 && right.isEditing)
    precondition(!right.commit(confirmReplacement: { false }) && right.isEditing && library.savedEdit(for: a) == cool)
    right.cancelEditing()
    precondition(right.edit == cool)
    right.beginEditing()
    left.revert()
    precondition(right.commit(confirmReplacement: { false }) && right.edit == PhotoEdit(),
                 "An unchanged editor must not overwrite a newer save")
    right.photoActions.perform(.rotateLeft)
    precondition(left.edit == right.edit && right.canUndo && !left.canUndo)
    left.beginEditing()
    precondition(left.commit() && right.canUndo, "Done without changes must preserve the other window's Undo")
    left.revert()
    precondition(!right.canUndo && right.edit == PhotoEdit())

    let renamed = root.appendingPathComponent("AA.png")
    let lock = try library.beginMoving([a])
    precondition((try? library.beginMoving([a])) == nil && library.isMoving(a))
    try fm.moveItem(at: a, to: renamed)
    try await library.recordMoves([a: renamed])
    library.notify(.renamed(a, renamed, library.accessCovering(renamed)))
    library.endMoving(lock)
    precondition(left.photo == renamed && right.photo == renamed && left.selection == renamed)
    let snapshot = try PhotoFileSnapshot(renamed)
    let trash = base.appendingPathComponent("Simulated Trash.png")
    try fm.moveItem(at: renamed, to: trash)
    let batch = PhotoTrashBatch(items: [.init(file: snapshot, trash: ScopedAccess(trash))], grants: [])
    await left.fileOperations.didRecycle(batch)
    precondition(left.photo == b && right.photo == b && right.total == 1 && left.canUndo && !right.canUndo)
    left.undo()
    try await settle { !left.fileOperations.isBusy }
    precondition(left.total == 2 && right.total == 2 && right.position == 1)
    precondition(grid.libraryCount == 1 && grid.selection == c && grid.searchText == "C")

    left.backToLibrary()
    right.backToLibrary()
    let album = try await library.createAlbum(named: "Test", photos: [renamed, b])
    right.chooseAlbum(album.id)
    right.openFromGrid(renamed)
    right.beginEditing()
    right.updateEdit(warm)
    try await library.removePhotos([renamed], from: album.id)
    precondition(right.isEditing && right.photo == renamed && right.edit == warm)
    right.cancelEditing()
    precondition(right.photo == b && right.total == 1)
    try await library.deleteAlbum(album.id)
    precondition(right.album == nil && right.photo == b && right.total == 3)
    left.chooseLibraryFolder(nil, favorites: true)
    try await library.setFavorite(true, for: [b])
    left.openFromGrid(b)
    try await library.setFavorite(false, for: [b])
    precondition(left.photo == nil && right.photo == b)
    right.backToLibrary()
    right.chooseLibraryFolder(folder)
    right.openFromGrid(b)
    right.beginEditing()
    right.updateEdit(warm)
    left.removeFolder(folder)
    precondition(right.folder == nil && right.photo == b && right.isEditing && right.edit == warm)
    precondition(!right.accessForAction(at: b).isEmpty && right.total == 1 && right.commit())
    right.backToLibrary()
    precondition(right.accessForAction(at: b).isEmpty && right.libraryCount == 1 && grid.selection == c)
    precondition((try? Data(contentsOf: b)) == data)
    print("Shared library edits, conflict resolution, moves, Trash Undo and scope changes across windows passed.")
}
