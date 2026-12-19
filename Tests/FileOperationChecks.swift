import AppKit

@MainActor
func checkFileOperations(_ base: URL) async throws {
    let fm = FileManager.default
    let directory = base.appendingPathComponent("File operations", isDirectory: true)
    let bin = directory.appendingPathComponent("Test Trash", isDirectory: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    try await checkCatalogMoves(directory, bin: bin)
    let first = directory.appendingPathComponent("Photo 1.JPG")
    let second = directory.appendingPathComponent("Photo 2.JPG")
    let third = directory.appendingPathComponent("Photo 3.JPG")
    let fourth = directory.appendingPathComponent("Photo 4.JPG")
    let original = Data([1, 2, 3, 4])
    let replacement = Data([5, 6, 7])
    for url in [first, second, third, fourth] {
        try original.write(to: url, options: .withoutOverwriting)
    }
    let photo = try PhotoFileSnapshot(first)
    let renamed = try photo.destination(named: "Summit")
    precondition(renamed.lastPathComponent == "Summit.JPG")
    for invalid in ["", "   ", ".", "..", "../photo", "X:Y", ".hidden", "bad\0name", String(repeating: "X", count: 260)] {
        precondition((try? photo.destination(named: invalid)) == nil)
    }
    try replacement.write(to: renamed)
    do {
        try photo.move(from: first, to: renamed)
        preconditionFailure("Rename replaced another file")
    } catch is CatalogError {}
    precondition((try? Data(contentsOf: renamed)) == replacement)
    try fm.removeItem(at: renamed)
    try photo.move(from: first, to: renamed)
    precondition(!fm.fileExists(atPath: first.path))
    precondition((try? Data(contentsOf: renamed)) == original)

    let symlink = directory.appendingPathComponent("Alias.jpg")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: renamed)
    precondition((try? PhotoFileSnapshot(symlink)) == nil)
    let parentAlias = base.appendingPathComponent("Parent alias", isDirectory: true)
    try fm.createSymbolicLink(at: parentAlias, withDestinationURL: directory)
    defer { try? fm.removeItem(at: parentAlias) }
    let files = try [renamed, second, third, fourth].map(PhotoFileSnapshot.init)
    try replacement.write(to: fourth, options: .atomic)
    var offered = [URL]()
    let (batch, failures) = await PhotoFileOperations.recycle(files, grants: [], using: { urls in
        offered.append(contentsOf: urls)
        var result = [URL: URL]()
        for url in urls where url != third {
            let destination = bin.appendingPathComponent("Trash " + url.lastPathComponent)
            do {
                try fm.moveItem(at: url, to: destination)
                // Finder may use a different spelling of the same parent path.
                let source = url == renamed ? parentAlias.appendingPathComponent(url.lastPathComponent) : url
                result[source] = destination
            } catch { preconditionFailure("Couldn’t move the temporary fixture: \(error)") }
        }
        return (result, "Unavailable")
    })
    precondition(offered == [renamed, second, third], "A replacement at the original path must be excluded")
    precondition(failures.count == 2 && batch.moves.count == 2)
    precondition(batch.moves[renamed]?.lastPathComponent == "Trash Summit.JPG")
    precondition(fm.fileExists(atPath: third.path))
    precondition((try? Data(contentsOf: fourth)) == replacement)
    let restored = batch.restore()
    precondition(restored.failures.isEmpty && restored.moves.count == 2)
    precondition((try? Data(contentsOf: renamed)) == original)
    precondition((try? Data(contentsOf: second)) == original)

    // The original path and the actual Trash URL can each be reused while
    // Undo is pending. Neither replacement should be overwritten or moved.
    for (url, destination) in batch.moves {
        try fm.moveItem(at: url, to: destination)
    }
    try replacement.write(to: second, options: .withoutOverwriting)
    try replacement.write(to: batch.moves[renamed]!, options: .atomic)
    let blocked = batch.restore()
    precondition(blocked.moves.isEmpty && blocked.failures.count == 2)
    precondition((try? Data(contentsOf: second)) == replacement)
    precondition((try? Data(contentsOf: batch.moves[second]!)) == original)
    precondition((try? Data(contentsOf: batch.moves[renamed]!)) == replacement)
    precondition(!fm.fileExists(atPath: renamed.path))
}

@MainActor
private func checkCatalogMoves(_ directory: URL, bin: URL) async throws {
    let parent = directory.appendingPathComponent("Library", isDirectory: true).resolvingSymlinksInPath()
    let nested = parent.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
    let first = nested.appendingPathComponent("Before.png")
    let second = nested.appendingPathComponent("Second.png")
    try png.write(to: first)
    try png.write(to: second)
    let library = PhotoLibrary(databaseURL: directory.appendingPathComponent("moves.sqlite"), watchChanges: false)
    library.addFolders([parent, nested])
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    while library.isIndexing {
        precondition(ProcessInfo.processInfo.systemUptime < deadline)
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(library.folders.count == 2 && library.count(in: nil) == 2)
    let grants = library.folders.compactMap { library.writableAccessCovering($0.url) }
    precondition(grants.count == 2)
    let model = Workspace(library: library)
    let edit = PhotoEdit(exposure: 0.75)
    try library.saveEdit(edit, for: first)
    model.openFromGrid(first)
    model.photoActions.perform(.rotateLeft)
    let rotated = edit.rotated(.left)
    precondition(model.edit == rotated && model.fileOperations.undoTitle == "Undo Rotate Left")
    let file = try PhotoFileSnapshot(first)
    let renamed = try file.destination(named: "After")
    try file.move(from: first, to: renamed)
    try await library.recordMoves([first: renamed])
    model.didRenamePhoto(from: first, to: renamed, access: grants.first)
    precondition(model.photo == renamed && model.edit == rotated && model.selection == renamed)
    precondition(library.savedEdit(for: first) == PhotoEdit())
    for folder in library.folders {
        precondition(library.index(of: first, in: folder.id) == nil)
        precondition(library.index(of: renamed, in: folder.id) != nil)
    }

    let (batch, failures) = await PhotoFileOperations.recycle([try PhotoFileSnapshot(renamed)], grants: grants, using: { urls in
        let target = bin.appendingPathComponent("After 2.png")
        do { try FileManager.default.moveItem(at: urls[0], to: target) }
        catch { preconditionFailure("Couldn’t move temporary catalog fixture: \(error)") }
        return ([urls[0]: target], nil)
    })
    precondition(failures.isEmpty)
    await model.fileOperations.didRecycle(batch)
    precondition(model.fileOperations.undoTitle == "Undo Move to Trash")
    precondition(model.photo == second && model.total == 1)
    precondition(library.count(in: nil) == 1 && library.savedEdit(for: renamed) == PhotoEdit())
    precondition(library.folders.allSatisfy { library.count(in: $0.id) == 1 })
    // A different file at the old path must not inherit the trashed photo's history.
    try png.write(to: renamed, options: .withoutOverwriting)
    model.fileOperations.discardRotations(for: renamed)
    let replacement = directory.appendingPathComponent("Replacement.png")
    try FileManager.default.moveItem(at: renamed, to: replacement)
    model.didRenamePhoto(from: renamed, to: replacement, access: grants.first)
    model.photoActions.perform(.rotateRight)
    precondition(model.fileOperations.undoTitle == "Undo Rotate Right")
    let offline = directory.appendingPathComponent("Offline.png")
    try FileManager.default.moveItem(at: second, to: offline)
    do {
        try model.fileOperations.undoLastStep()
        preconditionFailure("Undo should fail while the rotated photo is unavailable")
    } catch is CatalogError {}
    precondition(model.fileOperations.undoTitle == "Undo Rotate Right", "A failed rotation must not expose Trash Undo")
    try FileManager.default.moveItem(at: offline, to: second)
    model.undo()
    precondition(model.edit == PhotoEdit() && model.total == 1 && model.fileOperations.undoTitle == "Undo Move to Trash")
    model.undo()
    while model.fileOperations.isBusy {
        precondition(ProcessInfo.processInfo.systemUptime < deadline)
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(model.photo == second && model.total == 2)
    precondition(library.savedEdit(for: renamed) == rotated && model.fileOperations.undoTitle == "Undo Rotate Left")
    model.undo()
    precondition(model.photo == second && model.edit == PhotoEdit() && !model.canUndo)
    precondition(library.count(in: nil) == 2 && library.savedEdit(for: renamed) == edit)
    precondition(library.folders.allSatisfy { library.count(in: $0.id) == 2 })
    precondition((try? Data(contentsOf: renamed)) == png)

    // Fail the middle move. Only successful moves advance the count, and a
    // single Undo must restore successes on both sides of the failure.
    let skipped = directory.appendingPathComponent("Skipped.png")
    try png.write(to: skipped)
    let changed = directory.appendingPathComponent("Changed.png")
    try png.write(to: changed)
    let files = try [renamed, skipped, second, changed].map(PhotoFileSnapshot.init)
    var updates = [Int]()
    let (group, errors) = await PhotoFileOperations.recycle(files, grants: grants, progress: { deleted in
        updates.append(deleted)
    }) { urls in
        precondition(urls.count == 1)
        let url = urls[0]
        if url != renamed { precondition(updates.last == 1, "Progress must update between moves") }
        if url == skipped {
            // A file that changes while the batch runs must stay in place.
            do { try Data("replacement".utf8).write(to: changed) }
            catch { preconditionFailure("Couldn’t update the fixture: \(error)") }
            return ([:], "Unavailable")
        }
        let target = bin.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.moveItem(at: url, to: target) }
        catch { preconditionFailure("Couldn’t move temporary batch fixture: \(error)") }
        return ([url: target], nil)
    }
    precondition(updates == [1, 2] && errors.count == 2 && errors[0].contains(skipped.path))
    precondition(errors[1].contains(changed.path) && (try? Data(contentsOf: changed)) == Data("replacement".utf8))
    precondition(group.items.count == 2 && (try? Data(contentsOf: skipped)) == png)
    await model.fileOperations.didRecycle(group)
    precondition(library.count(in: nil) == 0 && model.fileOperations.undoTitle == "Undo Move to Trash")
    model.undo()
    while model.fileOperations.isBusy {
        precondition(ProcessInfo.processInfo.systemUptime < deadline)
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(!model.canUndo && library.count(in: nil) == 2 && library.savedEdit(for: renamed) == edit)
    precondition([renamed, second, skipped].allSatisfy { (try? Data(contentsOf: $0)) == png })
}
